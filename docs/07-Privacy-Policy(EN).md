# Privacy Policy (English)

**Effective date**: 2026-10-01

**Scope**: This Privacy Policy applies to the reading application **Readnest** (hereinafter the "App") developed and published by **Tong Lin (individual developer)** (hereinafter "we", "us", or "our").

> Note: This policy is hosted on the developer's website so that both the stores and users can reach it:
> English `https://kjlintong.github.io/privacy-en.html` ｜ Chinese `https://kjlintong.github.io/privacy.html`
> The web version is generated from this file by `store/tools/build_site.py` (output in `store/web/`).
> Developer identity: **Tong Lin · ltong9463@gmail.com (individual developer, no registered company)**.

---

## 1. How We Approach Your Data

This App uses a **local-first** architecture:

- Your bookshelf, reading progress, notes, statistics, and settings are **stored entirely in an on-device local database (SQLite)**;
- We **do not provide any account system, nor do we operate backend servers that collect or store your data**;
- We **do not sell, rent, or share your personal data with any third party for advertising or marketing purposes**.

---

## 2. What Data We Process

- **Locally stored data**: Book information you add or import (title, author, category, progress, rating, notes, cover, etc.), reading statistics, and app settings. This data exists only on your device.
- **Credentials you enter**: If you use the "WeRead Sync" or "LLM" features, you enter the corresponding API Key / Base URL / model name in Settings. These credentials **are stored only in your device's system keystore (Android Keystore / iOS Keychain, via flutter_secure_storage)** and **are never written in plaintext to the app's SQLite database**; they are never uploaded to us and are sent only to the endpoints you specify.
- **What we do not collect**: The App integrates no third-party analytics, advertising, crash-reporting, or on-device OCR SDKs, and does not collect device identifiers, precise location, or your behavioral data. Book-title recognition from photos and screenshots is performed by the multimodal AI service you configure yourself (section 3.2); it is opt-in and requires your explicit consent.

---

## 3. When Data Leaves Your Device

The App communicates with third-party services **only when you actively enable and configure the corresponding feature**. All communication goes through credentials you provide, to endpoints you choose.

### 3.1 WeRead Sync (optional)
- **Trigger**: You enter a WeRead API Key in Settings.
- **Recipient**: Tencent WeRead official gateway `https://i.weread.qq.com`.
- **Data sent**: API requests to fetch your bookshelf, reading progress, reading statistics, and store search.
- **Note**: Operated by Tencent with servers in China. If you do not enter the Key, the App never contacts this service.

### 3.2 LLM / AI Features (optional)
You may enter any OpenAI-compatible or Anthropic-protocol LLM endpoint (Base URL, API Key, model name). The following data is sent to your configured endpoint when you trigger the relevant feature:
- **Metadata completion**: A small amount of information (title, author) to complete missing book metadata.
- **Reading report generation**: A structured package containing (a) reading statistics computed locally — totals for finished/reading/wishlisted books, rating average, top categories and sources, reading minutes, streak, and shorter-window counts — plus your reading plans; and (b) the book records from the reporting period (**the count depends on your actual records in that period**; no artificial cap is applied). Each book record contains its internal ID, title, first author, category, reading status, rating, progress percentage, and the start/finish/added **dates** (day-level only). Records for the "next reads" candidate list use the same fields. **Note text, highlights, and underlines are never included.** The model receives this package solely to write the report narrative; no book covers are sent with it.
- **Discover-page AI recommendations**: When you trigger online recommendations on the Discover page, the App sends a locally computed shelf-profile summary — total book count, category distribution (top 6), **most-read author names with counts (top 5)**, reading-status distribution, and an optional topic keyword you enter. No book titles, notes, ratings, or dates are sent.
- **AI reading-profile tags**: When you tap to generate them, the App sends the statistics range, the total book count in that range, and status / category / source distribution counts. No titles, authors, notes, or individual book records are sent.
- **Screenshot / photo recognition (multimodal)**: Importing a bookshelf photo or screenshot uploads **the image you select (as JPEG)** to the multimodal endpoint you configured, to recognize book titles. This is the App's only recognition path for images — there is no on-device OCR. It is optional and requires your explicit consent.

> **Important consent**: Screenshots may contain personal information such as book titles and covers. Uploading images to a multimodal model is sensitive data processing. The App asks for your **explicit consent before the first upload** and remembers it; you can **revoke it at any time** under **Settings → Screenshot recognition → Allow image uploads to AI**. Once revoked, the next recognition attempt asks again. Refusing consent simply cancels image import — no image is uploaded, and no offline fallback exists.

### 3.3 Public Metadata Services (optional)
To complete book covers, descriptions, ISBN, etc., the App queries the following public APIs by title/author:
- Google Books API (`https://www.googleapis.com/books/v1/volumes`)
- Open Library (`https://openlibrary.org`)

These queries contain only the title/author of the book you are importing, used to match public bibliographic data. They are skipped automatically in networks where these services are unreachable, without interrupting import.

When a book has a cover image, the App **downloads that image directly from wherever it is hosted** (typically `books.google.com` or `covers.openlibrary.org`) in order to display it. Such a request contains nothing but the image address itself.

### 3.4 General web search service (optional)
The Discover page's "search + AI curation" recommendations require a general web search endpoint and API key that you configure yourself (the default endpoint is the Bing Search API). When triggered, the App sends a topic query (e.g. "<topic> book recommendations") and your search API key (authorization header) to your configured search endpoint; result titles and snippets are then sent to your configured LLM endpoint for curation. Your book titles, notes, and reading records are not sent. Without a search key configured, the App never contacts this service.

### 3.5 Update check (manual)
When you manually tap "Check for updates" in Settings, the App queries the GitHub Releases API (`api.github.com`) for the latest version. The request contains only the app name and version (User-Agent) — no user or device identifiers.

### 3.6 Recognition method (no on-device OCR)

Book-title recognition from photos and screenshots is performed **only** by the multimodal AI service you configure (section 3.2). The App does **not** bundle any on-device OCR engine. If you do not consent to image upload, image import is unavailable — no recognition data is produced or sent.

---

## 4. Permissions

- **Camera**: To photograph your bookshelf for title recognition. The photo is sent to your configured multimodal AI service only after you consent.
- **Photo / Media Library**: To pick a bookshelf screenshot from the album. It is sent to your configured multimodal AI service only after you consent.
- **Internet**: For the sync, AI, and metadata features above.

We invoke the corresponding permission only when you actually use the related feature, following the principle of minimal permission and purpose disclosure.

---

## 5. Data Security

- Your data is stored in the device-private directory; both the app sandbox and the system keystore are protected by the OS.
- Your API keys are stored in system-level secure storage (Android Keystore / iOS Keychain, via `flutter_secure_storage`) and are never written in plaintext to the app's SQLite database.
- You may export your data as a JSON file via the in-app "Export / Restore" feature for backup. The file is stored where you choose and managed by you; the App does not upload it automatically.
- You may also enable **automatic backup** under Settings → Data and choose an interval (daily, every 3 days, weekly, every 2 weeks, or monthly; weekly by default). When enabled, the App exports your whole database as a JSON file into the device folder `Download/Readnest/backups/`. That folder is managed by the system media library and **survives uninstalling the app**, so after reinstalling you can restore the full library via Settings → Data → Restore. Only the four most recent copies are kept; older ones are overwritten automatically, so files never accumulate without bound. Before a restore, the App first saves a local pre-restore snapshot so a mistaken restore can be undone. You manage that folder yourself, and the App never uploads its contents.

---

## 6. Children's Privacy

The App is not specifically directed to children under 13 and does not knowingly collect children's personal information. As the App has no account system, we do not actively verify user age.

---

## 7. Your Rights and Data Deletion

Because the App has no account dependency and all data is stored locally:

- **Access & export**: You may view all data in-app at any time and obtain a JSON copy via export.
- **Deletion**: Clearing app data in system settings or uninstalling the App permanently deletes all local data; exported backup files are deleted by you.
- If your jurisdiction grants rights to access, rectify, delete, port, or object to processing of your data (e.g., GDPR in the EU, CCPA in California), contact us via the details below.

---

## 8. Changes to This Policy

We may update this policy from time to time. Material changes will be communicated via in-app notice or update notes.

---

## 9. Contact Us

For any questions about this policy or your data, contact: **ltong9463@gmail.com**
Developer website: **https://kjlintong.github.io/**
Data Controller: **Tong Lin (individual developer, no registered company)**, established in: **China**

---

## 10. Pricing and Tips

Every feature of the App can be used at no cost. The App contains **no advertising, no in-app purchases and no subscriptions**.

If you would like to support continued development, you can open an external tipping page (Ko-fi) from **Settings → Support the Developer**. Tipping is **entirely voluntary and unlocks nothing** — the App works exactly the same either way. The page opens in your system browser, payment is handled by that third-party platform, and the App **takes no part in the transaction and never sees your payment details**.

---

*This policy was drafted by the developer. Before release, we recommend a review by qualified legal counsel against current regulations (GDPR, CCPA, PIPL, etc.).*
