# Architecture

This document explains how `supabase_image_kit` is built, why it behaves the way it does,
and what a future web release needs. For usage, see [README.md](README.md).

## Overview

```
FirestoreImageService ──► SupabaseImageService      (storage: upload / delete)
        │                        │
        │                        └─► platform/connectivity   (seam)
        ├─► ImageDocumentStore (+ VerifiableDocumentStore)   (Firestore access)
        └─► OrphanCleanupQueue ──► PendingDeleteStore
                                        └─► platform/pending_store (seam)
```

| Layer | Files | Responsibility |
|---|---|---|
| Setup | `image_kit.dart` | `SupabaseImageKit.initialize` / `isInitialized` |
| Orchestration | `firestore_image_service.dart` | Upload, save, rollback, verification, `deleteAndClear` |
| Storage | `supabase_image_service.dart` | Upload / delete in Supabase, URL ↔ path, connectivity pre-check |
| Documents | `document_store.dart` | The few Firestore operations needed, behind `ImageDocumentStore` |
| Cleanup | `orphan_cleanup_queue.dart`, `pending_delete.dart`, `file_pending_delete_store.dart` | Remember and later delete leftover images |
| Results | `result.dart`, `failure.dart` | `ImageResult` and the sealed `ImageKitFailure` family |
| Files | `image_picker_helper.dart`, `local_image_store.dart` | Picking and local file helpers (native) |
| Platform seams | `platform/` | Conditional imports for connectivity and default queue storage |

`lib/supabase_image_kit.dart` is the only public entry point. `FilePendingDeleteStore` and
`readFieldForVerification` are internal and not exported.

## Design decisions

### Failures are values

Image operations (upload, save, delete, pick) return an `ImageResult` and turn exceptions into a sealed
`ImageKitFailure`, so callers get an exhaustive `switch` and don't need `try`/`catch` around them.
Maintenance APIs follow their own contracts: `flushPendingDeletes` returns a `Future<int>` and
`OrphanCleanupQueue.add` returns a `Future<bool>`; neither throws. `OrphanCleanupQueue.pending` is the
exception: it throws if the list cannot be read.

### Firestore first, image second

- **Save:** read the old URL, upload the new image, write the URL, then delete the old image.
- **Clear:** clear the field first, then delete the image.

This order reduces the risk of a document pointing to a file that was already deleted. A spare file is
cheaper than a broken reference. The design uses verification and deferral to avoid that outcome as far as
possible, but it is not an absolute guarantee: another client or process changing the same document between
a check and a delete can still produce an inconsistency.

### Writes are single-attempt transactions

A plain `set()` offline stays in Firestore's queue and may be applied later, after the kit has rolled
back and reported a failure. `FirestoreDocumentStore.mergeFields` and `removeField` therefore use
`runTransaction(..., maxAttempts: 1)`, which fails right away when offline. `writeTimeout` bounds
every read and write, since a plain Firestore future may never complete.

### Refused vs. unclear

Only an explicit refusal (`permission-denied`, `unauthenticated`, `invalid-argument`, `not-found`,
`already-exists`, `failed-precondition`, `out-of-range`, `unimplemented`, `resource-exhausted`)
proves the write did not happen. Everything else may have been applied:

```
write fails
 ├─ refused ─────────────► delete new image now (rollback), report FirestoreFailure
 └─ unclear ─► ask the server (Source.server)
      ├─ document has new URL ─► success, keep image
      └─ old value / unreachable ─► delete nothing, queue with document + grace period
                                    └─ later: document uses it? keep : delete
```

`Future.timeout` does not cancel the request, so one read showing the old value cannot prove the write
will never land. The grace period (`unsettledGracePeriod`, default 2 minutes) is a practical bound,
not an absolute guarantee.

### The cleanup queue

- Entries are `PendingDelete` (bucket, URL, optional document path and field, optional `notBefore`).
- Entries with a document reference are verified against the server before deletion.
- Access is serialized inside the queue so concurrent calls cannot overwrite each other.
- `FilePendingDeleteStore` writes to a temp file and renames it (atomic), treats a missing or corrupt
  file as empty, and **throws** on real I/O errors, so a list it could not read is never overwritten.
- `add` returns `bool`; failures expose it as `cleanupQueued`, so callers know whether they still hold
  the only record of an image.
- After a successful operation the flush waits at most 5 seconds and continues in the background.

## Testability

`FirestoreImageService` takes an `ImageDocumentStore`, a `SupabaseImageService` and an
`OrphanCleanupQueue` (with `MemoryPendingDeleteStore` and an injectable clock), so the whole
rollback / verification / grace-period flow runs in plain unit tests without Firebase or Supabase.

| Test file | Covers |
|---|---|
| `test/rollback_test.dart` | Rollback, unclear writes, grace period, `deleteAndClear`, queue behavior |
| `test/file_pending_delete_store_test.dart` | Atomic writes, corrupt files, I/O errors |
| `test/supabase_image_kit_test.dart` | URL parsing, path generation, `PendingDelete` JSON, `ImageResult` |

## Platform seams

Everything platform-specific sits behind an interface or a conditional import:

| Concern | Interface / seam | Native (today) | Web (later) |
|---|---|---|---|
| Pending-delete persistence | `PendingDeleteStore` | `FilePendingDeleteStore` | add a `shared_preferences` store in `platform/pending_store_stub.dart` |
| Reachability check | `checkReachable` | DNS lookup of the Supabase host (cached 20 s) | already "always true" |
| Firestore access | `ImageDocumentStore` | `FirestoreDocumentStore` | same |
| Picking | `pickXFile` | same | same |

`XFile` is the cross-platform input type. The `File` methods stay for native users;
`uploadXFile` / `uploadXFileAndSave` are the equivalents without `dart:io`.

## Roadmap: web

Web is not supported in 1.x. None of the steps below breaks current users unless stated.

- Add the web `PendingDeleteStore` and use it in `pending_store_stub.dart`.
- Test in a real browser: Firestore transactions offline, `XFile.name` / `mimeType` from camera and
  gallery, Supabase CORS.
- `dart:io` is still imported by files that expose `File` (`supabase_image_service`,
  `firestore_image_service`, `image_picker_helper`, `local_image_store`) and by the internal
  `file_pending_delete_store`. This compiles for dart2js, but dart2wasm likely rejects it. If WASM
  is needed, release a **2.0.0** (a breaking change) where `XFile` is the primary type, the `File` API
  moves to a separate library (for example `supabase_image_kit_io.dart`) and the main library stops
  exporting `dart:io` files.
- Move `persistImage` / `deleteLocalImage` (native only) out of the main library at the same time.

## Dependency note

`supabase_flutter` is constrained to `^2.15.4`. Supabase has announced v3 (it renames `anonKey` to
`publishableKey`, introduces typed URLs and moves `storage_client` to `supabase_storage`). Widen the
range only after running the tests against v3.
