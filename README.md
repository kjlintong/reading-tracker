# Readnest

<p align="center">
  <img src="docs/images/app-icon.png" width="128" alt="Readnest icon">
</p>

<p align="center">
  <strong>Readnest</strong> is a quiet, private, local-first reading log for books, notes, reading plans, and the small reflections that come with them.
</p>

<p align="center">
  <a href="https://kjlintong.github.io/readnest.html">Product page</a> ·
  <a href="https://github.com/kjlintong/reading-tracker/releases">Releases</a> ·
  <a href="docs/07-Privacy-Policy%28EN%29.md">Privacy policy</a> ·
  <a href="ROADMAP.md">Roadmap</a> ·
  <a href="LICENSE">MIT license</a>
</p>

Your books, notes, and reading plans stay on your phone in a SQLite database. There is no Readnest account, no Readnest backend, and no cloud sync.

## Screens

| Bookshelf | Statistics | Reading profile |
|---|---|---|
| ![Bookshelf](docs/images/01-shelf.png) | ![Statistics](docs/images/02-stats.png) | ![Reading profile](docs/images/03-profile.png) |

| AI reading report | Notes and plans |
|---|---|
| ![AI reading report](docs/images/05-report.png) | ![Notes and plans](docs/images/07-notes.png) |

## What Readnest does

- **Bring books in from many places** — add books manually, scan a bookshelf photo or screenshot, import from WeRead, Goodreads, Notion, CSV, Open Library, or Google Books.
- **Keep one clean shelf** — every source is normalized into the same `Book` model. Fields Readnest does not store explicitly are preserved in `extra` metadata.
- **Merge duplicates carefully** — ISBN is used when available; otherwise title plus first author is used. Missing fields are filled in, but user-entered ratings, summaries, and notes are not overwritten.
- **Normalize categories** — platform-specific shelf names are mapped into a controlled category vocabulary so the same reading area does not split across statistics. Categories can be renamed, removed, or extended.
- **Keep daily reading sustainable** — daily plans repeat until the whole plan is finished. Reminders are local notifications.
- **Back up automatically** — Readnest can export your whole database to a file on a schedule you choose (daily, every 3 days, weekly, every 2 weeks, or monthly). The file is written to `Download/Readnest/backups/`, so it survives uninstalling the app: reinstall and restore the whole library from **Settings → Data → Restore**. Only the four most recent copies are kept, and older ones are overwritten automatically, so files never pile up.
- **Look back honestly** — charts cover reading status, categories, monthly trends, ratings, progress, and source platforms. Readnest does not invent reading time or streak data it cannot measure.
- **Make reading your own** — create a reading profile with preference bubbles and personality tags, then export or share it as an image.
- **Optional AI reports** — when enabled, Readnest sends locally computed statistics to a model you configure, together with the book records from the reporting period (the count depends on your actual records in that period) (internal ID, title, first author, category, status, rating, progress, and start/finish/added dates). Reading plans are included. Note text, highlights, and underlines are never sent.
- **Work offline** — core reading features do not require an account or network. Book-title recognition from photos/screenshots is done by the multimodal model you configure (BYOK) after your explicit consent; there is no on-device OCR.
- **Multiple languages and themes** — Chinese, English, German, French, and Spanish are supported, with light/dark mode following the system setting.

## Download

The latest Android APK is available in [GitHub Releases](https://github.com/kjlintong/reading-tracker/releases).

> iOS is not yet published on the App Store. The source is ready for a signed iOS build if you have the required Apple and macOS/Codemagic setup.

## Repository layout

```text
app/                Flutter client; local-first and backend-free
├── lib/
│   ├── models/     Book, ReadingLog, Note, ReadingPlan, enums, categories
│   ├── data/       SQLite schema, repositories, statistics aggregation
│   ├── import/     CSV, bookshelf image parsing (BYOK multimodal), fallback enrichment
│   ├── ai/         OpenAI-compatible and Anthropic-style AI clients
│   ├── services/   local notifications, export/share helpers
│   └── ui/         shelf, notes, stats, profile, settings screens
├── test/           logic, widget, golden, and store screenshot tests
├── assets/seed/    sample reading data
└── tool/checks/    pure Dart validation scripts

store/              app store assets: screenshots, icons, listing copy
tools/              Node data tools for CSV parsing and report preparation
scripts/            environment checks, screenshot, and release helpers
docs/               technical notes, data-source notes, privacy policy, release docs
```

## Build from source

Requirements:

- Flutter 3.24.x / Dart 3.5.x
- Android SDK 34

```bash
git clone https://github.com/kjlintong/reading-tracker.git
cd reading-tracker/app
flutter pub get
flutter run                         # run on a device or emulator
flutter build apk --release         # build the Android APK
```

The first time you run widget or golden tests, Chinese text may need a local CJK font fixture:

```bash
cp /mnt/c/Windows/Fonts/simhei.ttf test/fixtures/     # Windows/WSL example
cp ~/dev/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf test/fixtures/
```

For Linux/WSL desktop debugging, install the usual GTK and build dependencies such as `clang`, `cmake`, `ninja-build`, `pkg-config`, `libgtk-3-dev`, and `liblzma-dev`. `image_picker` is an Android/iOS plugin, so Linux builds may skip or warn about it.

## Tests

```bash
cd app && flutter test                              # Flutter logic, widget, and golden tests
cd tools && node test/smoke.mjs                     # CSV parsing and enrichment fallback tests
cd tools && node test/category.test.mjs             # category normalization tests
cd app && dart run tool/checks/seed_check.dart      # seed data integrity check
cd app && dart run tool/checks/category_check.dart  # controlled vocabulary check
```

Generate app store screenshots using Flutter’s software renderer:

```bash
STORE_SHOTS=1 flutter test test/store_screenshots_test.dart
```

## Optional configuration

```bash
cd tools && cp .env.example .env
```

Useful variables:

- `WEREAD_API_KEY` — `wrk-` key from <https://weread.qq.com/r/weread-skills>, used for WeRead import.
- `LLM_API_KEY`, `LLM_BASE_URL`, `LLM_MODEL` — OpenAI-compatible model settings used for metadata fallback and AI report generation.

These are optional. Leave them unset if you do not need WeRead import or AI report generation.

## Privacy

Readnest is local-first:

- Reading data lives only on the user’s device.
- Book-title recognition from photos/screenshots uploads the selected image to the multimodal model you configure (BYOK), after explicit consent; it is revocable in Settings → Screenshot recognition. There is no on-device OCR.
- Optional AI reports send locally computed statistics plus the book records from the reporting period (the count depends on your actual records in that period) (internal ID, title, first author, category, status, rating, progress, dates) and your reading plans. Note text, highlights, and underlines are not sent.
- LLM keys are supplied by the user and used against the endpoint the user chooses.
- Automatic backups are written to `Download/Readnest/backups/` on the device itself, in a folder the user can see and manage. They are never uploaded anywhere. This protects against losing data when the app is uninstalled or reinstalled — but the copy lives on the same device, so a lost or damaged device still takes the backup with it. Export important data to a computer or cloud storage separately if you need an off-device copy.

See the [English privacy policy](docs/07-Privacy-Policy%28EN%29.md) for the full statement.

## Supporting Readnest

Readnest is free and ad-free. If it helps you keep your reading life, you can support continued development through:

- <https://afdian.com/a/ryanlintong>
- <https://ko-fi.com/ryanlin65969>

## License

[MIT](LICENSE)
