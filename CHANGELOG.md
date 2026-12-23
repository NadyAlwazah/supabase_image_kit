# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## 1.1.0

### Fixed

- README: document that `remove()` requires both the `SELECT` and `DELETE`
  Storage policies. Without them, rollback and cleanup may leave files behind.
- Two concurrent uploads (or an upload during `deleteAndClear`) could leave a
  file behind. The old URL is now read in the same transaction as the write
  (up to 5 attempts when the document changes in between).
- When a write is not settled, the old image is queued too, so it is removed if
  the write lands later.
- `deleteAndClear` with an unclear result now waits for the grace period before
  judging the image.

### Added

- `AtomicImageDocumentStore`, an optional interface for custom document stores.

## 1.0.0

First stable release.

### Added

- **`SupabaseImageKit.initialize`**: one-line setup with your own Supabase URL and
  publishable key (the legacy `anon` key works too), plus `isInitialized`.
- **`FirestoreImageService`**, the main entry point: `pickUploadAndSave`,
  `uploadAndSave`, `uploadXFileAndSave`, `deleteAndClear` and `flushPendingDeletes`.
  Each call picks or uploads an image to Supabase Storage, keeps only its URL in a
  Firestore document, and deletes the previous image.
- **`SupabaseImageService`** for Storage only: `uploadImage`, `uploadXFile`,
  `deleteImage`, `deleteImageByUrl`, `replaceImage`, `pickAndUpload`, `generatePath`,
  `generatePathForName` and `pathFromUrl`.
- **Rollback and verification.** An explicit Firestore refusal (`permission-denied`,
  `invalid-argument`, ...) deletes the new image immediately. If the outcome is
  unclear (timeout, `unavailable`, lost connection) the server is asked; if the
  document already points to the new image the call succeeds, otherwise nothing is
  deleted yet and the image is judged after a grace period
  (`FirestoreImageService.unsettledGracePeriod`, default 2 minutes), because a
  timed-out request may still reach Firestore.
- **`deleteAndClear`** clears the Firestore field first, then deletes the image, so a
  document is less likely to point to a missing file. Unclear results are verified with the
  server in the same way.
- **Cleanup queue** (`OrphanCleanupQueue`, `PendingDelete`, `PendingDeleteStore`,
  `MemoryPendingDeleteStore`): leftover images are saved on the device (atomic JSON
  file) and deleted automatically after the next successful operation, or on
  `flushPendingDeletes()`. Entries from unclear writes remember their document and
  field and are only deleted if that document does not use the image.
- **Transactional writes.** Firestore writes use a single-attempt transaction, so
  they fail immediately when offline instead of being queued and applied later.
  `writeTimeout` (default 15 s) bounds every read and write.
- **`ImageResult<T>`** (`ImageOk` / `ImageErr`) with `fold`, `isOk`, `valueOrNull`
  and `failureOrNull`, and a sealed **`ImageKitFailure`** family: `NoInternetFailure`,
  `CancelledFailure`, `InvalidUrlFailure`, `StorageFailure`, `FirestoreFailure`,
  `NotInitializedFailure` and `UnknownFailure`. `StorageFailure` and `FirestoreFailure`
  report leftovers with `orphanedImageUrl`, `uncertainImageUrl` and `cleanupQueued`.
- **Safe URL handling.** `deleteImageByUrl` and `pathFromUrl` reject URLs from another
  Supabase project (host check) and `..` segments, and never throw.
- **Connectivity pre-check** that resolves your Supabase host (cached for 20 s) instead
  of a third-party site, replaceable with your own `connectivityCheck`.
- **Pickers and helpers:** `pickImage`, `pickXFile`, `persistImage`, `deleteLocalImage`.
- **Extension points** for custom backends and tests: `ImageDocumentStore`,
  `VerifiableDocumentStore`, `FirestoreDocumentStore`, `OrphanCleanupQueue` and
  `PendingDeleteStore`.
- Full dartdoc coverage of the public API, a runnable `example/`, and tests for the
  rollback, verification and queue behavior.

### Platforms

Android, iOS, macOS, Windows and Linux. Web is not supported yet; see
[ARCHITECTURE.md](ARCHITECTURE.md) for the plan.
