# supabase_image_kit

Pick an image, upload it to **Supabase Storage**, and keep only its **URL** in **Firestore**.
The package is designed to reduce the risk of broken references and orphaned files through rollback, verification, and deferred cleanup.

Handy when Firebase Storage isn't available on your plan, or you simply prefer Supabase for files.

```dart
final result = await FirestoreImageService().pickUploadAndSave(
  source: ImageSource.gallery,
  bucket: 'images',
  documentPath: 'users/$uid',
  field: 'avatarUrl',
);
result.fold((failure) => print(failure.message), (url) => print('Saved $url'));
```

## Features

- **One call:** pick → upload → save URL → delete the old image.
- **Rollback** when Firestore refuses the write, and **verification** when the outcome is unclear (timeouts, dropped connections).
- **Cleanup queue:** leftover files are remembered on the device (survives restarts) and deleted automatically.
- **Simple results, no `dartz`:** image operations return an `ImageResult`, so you can handle expected failures without relying on exceptions. Use `fold` or a `switch`.
- **Sealed failures:** the compiler checks that your `switch` covers every case.
- **No keys inside the package:** you use **your own** Supabase project.
- **Replaceable layers:** swap the Firestore access, the connectivity check, or the queue storage, and test without Firebase or Supabase.

| Piece | What it does |
|---|---|
| `SupabaseImageKit` | One-line setup: `initialize(...)`, `isInitialized` |
| `FirestoreImageService` | **Main entry point.** Image → Supabase bucket, URL → Firestore document: `pickUploadAndSave`, `uploadAndSave`, `uploadXFileAndSave`, `deleteAndClear`, `flushPendingDeletes` |
| `SupabaseImageService` | Storage only: `uploadImage`, `uploadXFile`, `deleteImage`, `deleteImageByUrl`, `replaceImage`, `pickAndUpload`, `generatePath`, `pathFromUrl` |
| `ImageResult<T>` | `ImageOk` / `ImageErr` with `fold`, `isOk`, `valueOrNull`, `failureOrNull` |
| `ImageKitFailure` | Sealed family of failures, safe to `switch` over |
| `pickImage()` / `pickXFile()` | Camera / gallery picker (`File?` / `XFile?`) |
| `persistImage()` / `deleteLocalImage()` | Copy a temp picker file into the app documents folder / delete a local file |
| `OrphanCleanupQueue`, `PendingDeleteStore` | The cleanup queue and its storage (extension points) |

## Contents

- [Requirements](#requirements) · [Install](#install)
- [Setup](#setup): [Firebase](#1-firebase) · [Supabase project](#2-supabase-project) · [Initialize](#3-initialize-in-main) · [Platform permissions](#4-platform-permissions)
- [Quick start](#quick-start) · [How it stays consistent](#how-it-stays-consistent)
- [API reference](#api-reference) · [Handling failures](#handling-failures) · [Cleanup queue](#cleanup-queue)
- [Storage only](#storage-only) · [Customizing](#customizing) · [Testing](#testing-your-app)
- [Security](#security) · [Troubleshooting](#troubleshooting) · [FAQ](#faq)
- [Platforms](#platforms) · [More docs](#more-docs) · [License](#license)

## Requirements

- Dart `>=3.0.0 <4.0.0`, Flutter `>=3.10.0`
- A Firebase project with **Cloud Firestore** (set up in your app with `firebase_core`)
- A **Supabase** project with a **public** Storage bucket

The package depends on `supabase_flutter ^2.15.4`, `cloud_firestore >=5.0.0 <8.0.0`, `image_picker`, `path_provider` and `path`.

## Install

From [pub.dev](https://pub.dev/packages/supabase_image_kit):

```bash
flutter pub add supabase_image_kit
```

or add it to `pubspec.yaml` yourself:

```yaml
dependencies:
  supabase_image_kit: ^1.1.0
```

Other sources (local path or git):

```yaml
dependencies:
  supabase_image_kit:
    path: ../supabase_image_kit
  # or from git:
  # supabase_image_kit:
  #   git:
  #     url: https://github.com/NadyAlwazah/supabase_image_kit.git
```

```dart
import 'package:supabase_image_kit/supabase_image_kit.dart';
```

The barrel file also re-exports `ImageSource` and `XFile` from `image_picker`, so you don't need a separate import for the basics.

## Setup

### 1. Firebase

Set up Firebase and Firestore in your app as usual (`firebase_core`, `Firebase.initializeApp()`).
The kit uses `FirebaseFirestore.instance` unless you pass your own instance.

Your **Firestore rules** must allow what the kit does on the document you choose:

| Operation | Firestore access needed |
|---|---|
| `uploadAndSave` / `pickUploadAndSave` | `get` (read the old URL, unless `deleteOldImage: false`) and `create` / `update` |
| `deleteAndClear` | `get` and `update` |

Example (each user owns their own document):

```
match /users/{uid} {
  allow read, write: if request.auth != null && request.auth.uid == uid;
}
```

### 2. Supabase project

1. Create a **public** bucket (e.g. `images`). The kit stores public URLs, so the bucket must be public.
2. In the bucket settings set a **file size limit** (e.g. 5 MB) and **allowed MIME types**
   (e.g. `image/jpeg, image/png, image/webp`).
3. Add Storage policies. If you authenticate with Firebase (not Supabase Auth), requests arrive as `anon`:

```sql
create policy "upload images" on storage.objects
  for insert to anon with check (bucket_id = 'images');

-- remove() needs BOTH select and delete
create policy "select images" on storage.objects
  for select to anon using (bucket_id = 'images');

create policy "delete images" on storage.objects
  for delete to anon using (bucket_id = 'images');

-- only needed if you use upsert: true
create policy "update images" on storage.objects
  for update to anon using (bucket_id = 'images');  
```

**Note:** Rollback and cleanup require the `INSERT`, `SELECT`, and `DELETE` policies. Be aware that the `SELECT` policy also allows anyone holding your anon key to list the files in this bucket.

See [Security](#security) before shipping.

**Where to find the URL and key:** Supabase dashboard → your project → *Project Settings* → *API* →
copy **Project URL** and the **publishable key** (the legacy **anon public** key works too).
**Never** use the `service_role` key in the app.

### 3. Initialize in `main()`

Every developer uses **their own** Supabase project: the package contains no URL or key.

```dart
await Firebase.initializeApp();

await SupabaseImageKit.initialize(
  supabaseUrl: const String.fromEnvironment('SUPABASE_URL'),
  publishableKey: const String.fromEnvironment('SUPABASE_KEY'),
);
```

Run with:

```bash
flutter run \
  --dart-define=SUPABASE_URL=https://xxxx.supabase.co \
  --dart-define=SUPABASE_KEY=sb_publishable_...
```

so the key is not committed to GitHub.

- Safe to call more than once.
- Already call `Supabase.initialize(...)` yourself? Skip `SupabaseImageKit.initialize`.
- `SupabaseImageKit.isInitialized` tells you whether Supabase is ready.
- If you forget this step, calls return a `NotInitializedFailure` with a clear message (nothing throws).

### 4. Platform permissions

Camera / photo-library permissions for `image_picker` must be configured in **your app**
(for example the `NSCameraUsageDescription` and `NSPhotoLibraryUsageDescription` keys in iOS `Info.plist`).
See the [image_picker docs](https://pub.dev/packages/image_picker). On desktop, check what `image_picker`
supports for `ImageSource.camera` on your platform.

## Quick start

You choose the Supabase `bucket` and the Firestore `documentPath`:

```dart
final images = FirestoreImageService();

final result = await images.pickUploadAndSave(
  source: ImageSource.gallery,
  bucket: 'images',                 // Supabase bucket
  documentPath: 'users/$uid',       // Firestore document (even number of segments)
  field: 'avatarUrl',               // field that holds the URL (default: imageUrl)
  folder: 'avatars/$uid',           // folder inside the bucket (optional)
  extraData: {'name': 'Ahmad'},     // other fields saved in the same write (optional)
);

result.fold(
  (failure) => print(failure.message),
  (url) => print('Saved $url'),
);
```

Remove the image and the field:

```dart
await images.deleteAndClear(
  bucket: 'images',
  documentPath: 'users/$uid',
  field: 'avatarUrl',
);
```

Already have a `File` or an `XFile`? Use `uploadAndSave` / `uploadXFileAndSave`:

```dart
await images.uploadAndSave(
  file: file,
  bucket: 'images',
  documentPath: 'stores/store1/products/$productId',
  folder: 'products/$productId',
  extraData: {'name': 'Shoes', 'price': 49.9},
);
```

A complete runnable snippet, including turning a failure into user text, is in [`example/main.dart`](example/main.dart).

## How it stays consistent

`uploadAndSave` / `uploadXFileAndSave` / `pickUploadAndSave` do this:

1. **Read the old URL** from the document (if any). If this read fails or times out, nothing is uploaded and you get a `FirestoreFailure`.
2. **Upload** the new image to the bucket. If this fails, Firestore is never written.
3. **Merge-write** the URL (+ `extraData`) into the document. Other fields are kept; the document is created if missing.
   The write is a Firestore *transaction*, so it is not queued while offline and applied later. When replacing an image, the old URL is read in the same transaction, so concurrent uploads do not both replace the same old image (custom stores need AtomicImageDocumentStore for this).
4. **Delete the old image** from Supabase. If that fails, the call still succeeds and the old image is queued for cleanup.

What happens when step 3 fails depends on **why**:

| Firestore says… | The kit does | You get |
|---|---|---|
| **Refused** (`permission-denied`, `unauthenticated`, `invalid-argument`, `not-found`, `already-exists`, `failed-precondition`, `out-of-range`, `unimplemented`, `resource-exhausted`) | The write certainly did not happen: deletes the new image now, keeps the old one | `FirestoreFailure` |
| **Unclear** (timeout after `writeTimeout`, `unavailable`, connection lost) and the server **confirms** the write | Keeps the new image, continues | Success |
| Unclear and the server shows the **old** value, or **can't be reached** | **Deletes nothing now.** Keeps the image, queues it, and judges it after a grace period (`unsettledGracePeriod`, default 2 min) | `FirestoreFailure.uncertainImageUrl` |

Why not roll back as soon as one read shows the old value? A timeout on the client does **not** cancel the request:
it may still reach Firestore a moment later, and a single read cannot prove it never will. So an unclear write is
never judged by one read: after the grace period the cleanup checks the document again and deletes the image only
if the document still does not point to it. A spare file is cheaper than a document pointing to a missing image.
(The grace period is a bound on how late a request can realistically arrive, not an absolute guarantee.)

`deleteAndClear` follows the same idea: Firestore is cleared **first**, then the file is deleted, so the Firestore field is
cleared before the image is deleted, reducing the risk of broken references.

| Clearing the field… | The kit does |
|---|---|
| fails, and it was **refused** (or the document had no image) | Fails immediately, deletes nothing |
| has an **unclear** result, and the server says the field is **gone** | Deletes the image |
| has an **unclear** result, and the server says the field is **still there** | Deletes nothing, returns the failure |
| has an **unclear** result, and the server **can't be reached** | Keeps the image, queues it with its document, returns `FirestoreFailure.uncertainImageUrl` |
| succeeds, but the **Supabase delete fails** | Returns `StorageFailure.orphanedImageUrl` and queues the file |

## API reference

### `FirestoreImageService`

```dart
FirestoreImageService({
  SupabaseImageService? storage,
  FirebaseFirestore? firestore,
  ImageDocumentStore? store,
  OrphanCleanupQueue? orphanQueue,
  Duration writeTimeout = const Duration(seconds: 15),
  Duration unsettledGracePeriod = const Duration(minutes: 2),
})
```

It can be created before `Firebase` / `Supabase` are initialized (they are resolved on first use).

| Method | Returns | Purpose |
|---|---|---|
| `pickUploadAndSave(...)` | `ImageResult<String>` | Pick from camera/gallery, upload, save the URL. `CancelledFailure` if the user closes the picker. |
| `uploadAndSave(...)` | `ImageResult<String>` | Same flow for a `File` you already have. |
| `uploadXFileAndSave(...)` | `ImageResult<String>` | Same flow for an `XFile` (uploaded as bytes). |
| `deleteAndClear(...)` | `ImageResult<void>` | Remove the field from Firestore, then delete the image. |
| `flushPendingDeletes()` | `Future<int>` | Run the cleanup queue now; returns how many entries were cleared. Never throws. |

Parameters:

| Parameter | Default | Meaning |
|---|---|---|
| `bucket` | required | Supabase bucket. |
| `documentPath` | required | Firestore document path, e.g. `users/abc123` (even number of segments). |
| `field` | `'imageUrl'` | Document field that holds the URL. |
| `folder` | `''` | Folder inside the bucket. Paths are generated as `folder/<microseconds>_<random>.<ext>`, so uploads never collide. |
| `extraData` | `null` | Other fields written in the same operation. |
| `deleteOldImage` | `true` | Delete the image the field pointed to before. When `false`, the old URL is not even read. |
| `source` *(pick only)* | required | `ImageSource.camera` or `ImageSource.gallery`. |
| `imageQuality` *(pick only)* | `85` | JPEG quality 0–100. |
| `maxWidth` / `maxHeight` *(pick only)* | `null` | Resize limits for the picked image. |
| `file` | required | `File` (`uploadAndSave`) or `XFile` (`uploadXFileAndSave`). |

Constructor options: `writeTimeout` is how long to wait for Firestore to confirm a read or write (offline, Firestore
would otherwise wait forever). `unsettledGracePeriod` is how long an unclear image is left alone before the cleanup judges it.

### `SupabaseImageService`

```dart
SupabaseImageService({SupabaseClient? client, ConnectivityCheck? connectivityCheck})
```

| Method | Purpose |
|---|---|
| `uploadImage({file, bucket, path?, folder, upsert})` | Upload a `File`, get its public URL. |
| `uploadXFile({file, bucket, path?, folder, upsert})` | Upload an `XFile` as bytes. The content type comes from the MIME type or the extension; if the name has no extension, one is added from the MIME type. |
| `deleteImage({bucket, path})` | Delete the object at `path`. |
| `deleteImageByUrl({bucket, url})` | Delete using the public URL stored in Firestore. Only URLs of **your** project and that bucket are accepted, otherwise `InvalidUrlFailure`. Never throws. |
| `replaceImage({file, bucket, oldUrl?, folder})` | Upload, then delete the old image. A failed old-image delete does not fail the call (Storage only: no queue, no Firestore). |
| `pickAndUpload({source, bucket, folder, imageQuality, maxWidth, maxHeight})` | Pick and upload. |
| `SupabaseImageService.generatePath(file, {folder})` / `generatePathForName(name, {folder})` | Build a unique object path. |
| `SupabaseImageService.pathFromUrl(url, bucket, {expectedHost})` | Extract the object path from a public URL, or `null`. Rejects other hosts (when `expectedHost` is given), `..` segments and malformed encoding. |

`upsert: true` overwrites an existing object at the same `path`.
Without `path`, a unique one is generated, which is the recommended default.

### `ImageResult<T>`

```dart
final text = result.fold(
  (failure) => 'Failed: ${failure.message}',
  (url) => 'Saved $url',
);

result.isOk;          // bool
result.valueOrNull;   // T? (the URL on success)
result.failureOrNull; // ImageKitFailure?

switch (result) {
  case ImageOk(:final value):    // ...
  case ImageErr(:final failure): // ...
}
```

### Helpers

| Function | Purpose |
|---|---|
| `pickXFile(source, {imageQuality, maxWidth, maxHeight})` | Picker returning an `XFile?` (works without `dart:io`). |
| `pickImage(source, ...)` | Same, returning a `File?` (native only). |
| `persistImage(file, {prefix})` | Copy a temp picker file into the app documents folder so it survives cache cleanups. |
| `deleteLocalImage(file)` | Delete a local file if it exists. Never throws. |

## Handling failures

Every failure carries an English `message` meant for logs; show your own text to users.

```dart
switch (failure) {
  case NoInternetFailure():      // show "no connection"
  case CancelledFailure():       // user closed the picker: ignore
  case InvalidUrlFailure():      // URL isn't from your project / bucket
  case NotInitializedFailure():  // forgot SupabaseImageKit.initialize
  case StorageFailure(:final message, :final statusCode, :final orphanedImageUrl):
    // policy / bucket problem
  case FirestoreFailure(:final code, :final uncertainImageUrl):
    // rules / bad document path / unclear write
  case UnknownFailure(:final message):
}
```

| Failure | When |
|---|---|
| `NoInternetFailure` | The Supabase host can't be resolved (or your own `connectivityCheck` returned `false`). |
| `CancelledFailure` | The user closed the picker without choosing. |
| `InvalidUrlFailure` | The URL is not from your project / the given bucket. |
| `NotInitializedFailure` | Supabase was not initialized. |
| `StorageFailure` | Supabase Storage rejected the request. `statusCode` holds the HTTP status when available. |
| `FirestoreFailure` | A Firestore read/write failed. `code` is the Firebase error code, or `timeout`. |
| `UnknownFailure` | Anything else. |

Fields on `StorageFailure` and `FirestoreFailure`:

| Field | Meaning |
|---|---|
| `orphanedImageUrl` | A file is left in Supabase that no document uses (the rollback or delete failed). |
| `uncertainImageUrl` | The file was **kept** because the document might use it. Don't delete it yourself. |
| `cleanupQueued` | `true` = the leftover is saved on the device and handled automatically. `false` = it could not be saved (disk error): keep the URL yourself. |

## Cleanup queue

Leftover files (failed rollback, failed old-image delete, failed `deleteAndClear` delete, unclear writes) are saved in a
small JSON file on the device (survives restarts) and handled automatically after the next successful operation
(it waits at most 5 s; slower work continues in the background). You can also call it yourself, e.g. at app start:

```dart
final cleared = await images.flushPendingDeletes();
```

How a flush behaves:

- Entries still inside their grace period are skipped.
- Entries from unclear writes remember their document and field: they are deleted **only if** the document does not point to them.
  If the server can't be reached, they stay queued.
- It stops at the first "no internet" and keeps the rest for later.
- Entries with an invalid URL are dropped (they could never succeed).
- Writes to the queue file are atomic (temp file + rename), and a queue that can't be read is never overwritten.

On platforms without a file system the default store is in memory only; implement `PendingDeleteStore` to persist it elsewhere.

## Storage only

If you don't use Firestore, use `SupabaseImageService` directly (no rollback or queue is involved here):

```dart
final storage = SupabaseImageService();

final result = await storage.pickAndUpload(
  source: ImageSource.camera,
  bucket: 'images',
  folder: 'posts',
);

// Only URLs of your project and that bucket are accepted.
await storage.deleteImageByUrl(bucket: 'images', url: url);
```

## Customizing

```dart
// Your own connectivity check (default: resolve your Supabase host).
SupabaseImageService(connectivityCheck: () async => await myChecker.hasConnection);

// Your own Firestore instance, a different write timeout, or grace period.
FirestoreImageService(
  firestore: myFirestore,
  writeTimeout: const Duration(seconds: 30),
  unsettledGracePeriod: const Duration(minutes: 5),
);

// Keep the cleanup list somewhere else.
FirestoreImageService(orphanQueue: OrphanCleanupQueue(store: MyPendingDeleteStore()));
```

Extension points: `ImageDocumentStore` (another document backend; add `VerifiableDocumentStore` for server-side verification
reads), `PendingDeleteStore`, `OrphanCleanupQueue`, `MemoryPendingDeleteStore`. `PendingDeleteStore` implementations must **throw**
on I/O errors, so the queue can tell you an entry was not saved.

With GetX:

```dart
Get.put(FirestoreImageService());          // register
final images = Get.find<FirestoreImageService>();
```

With `upsert: true` the public URL stays the same, so cached images may not refresh immediately.

## Testing your app

The Firestore and storage layers are replaceable, so you can test your own code without Firebase or Supabase:
implement `ImageDocumentStore` (and optionally `VerifiableDocumentStore`), extend `SupabaseImageService`, and pass
them in:

```dart
FirestoreImageService(
  store: myFakeStore,
  storage: myFakeStorage,
  orphanQueue: OrphanCleanupQueue(store: MemoryPendingDeleteStore()),
);
```

See [`test/rollback_test.dart`](test/rollback_test.dart) for complete fakes covering every scenario above. Run the package tests with:

```bash
flutter test
```

## Security

With Firebase authentication, Supabase sees every request as `anon`, so the policies above allow **anyone holding your anon key**
to write to the bucket and to **delete or overwrite every file in it**. The key can be extracted from the app.

- Fine for learning projects and prototypes.
- For production use Supabase Auth, or an Edge Function that verifies the Firebase token.
- Restrict the bucket with a file size limit and allowed MIME types, and scope policies with `storage.foldername(name)` or similar conditions where you can.
- Never put the `service_role` key in the app.
- Keep the key out of source control (`--dart-define`).

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `NotInitializedFailure` | `SupabaseImageKit.initialize` (or `Supabase.initialize`) was not called before the first use. |
| `StorageFailure` with status `403` / "violates row-level security" | Missing `INSERT` policy for role `anon`, or the policy names another bucket. |
| An image is not deleted, yet no error is reported | Check the `SELECT` and `DELETE` policies for role `anon`: `remove()` needs both, and Supabase may not return an error when one is missing. Test a delete once while setting up. |
| `StorageFailure` with status `404` / "Bucket not found" | Wrong bucket name, or the bucket doesn't exist. |
| `StorageFailure` about size or MIME type | The bucket's file size limit or allowed MIME types reject the image. |
| `FirestoreFailure` code `permission-denied` | Your Firestore rules reject the read or write; the new image was rolled back. |
| `FirestoreFailure` code `timeout` or `unavailable` | Poor connection. The image is kept (`uncertainImageUrl`) and checked after the grace period, and the kit does not delete a file the document may still use while the outcome is unclear. |
| `NoInternetFailure` although the network works | The Supabase host can't be resolved (DNS / firewall / wrong URL). Check the URL or pass your own `connectivityCheck`. |
| `InvalidUrlFailure` | The URL belongs to another project or bucket (or a custom domain you changed). |
| Old image still shown after replacing | The app caches the old URL: use a new path (default) rather than `upsert: true`. |

## FAQ

**Does the app wait for the cleanup?** No. After a successful operation the cleanup waits at most 5 s; if slower, it continues in the background.

**Can it delete an image my document uses?** The design reduces this risk. The old image is deleted only after the new reference was saved successfully,
or, in `deleteAndClear`, after the reference was removed. A new image is deleted only after Firestore clearly refused the write,
or after the grace period when the document still doesn't point to it. When in doubt, the kit keeps the file.
It is not an absolute guarantee: if another client or process changes the same document between the check and the delete, an inconsistency is still possible.

**Why is the write a transaction?** A plain `set()` offline stays in Firestore's queue and may be applied later, after the kit already rolled back and reported a failure. A transaction fails immediately when offline.

**Can I store the URL in a different field or a nested document?** Yes: `field` is any top-level field name and `documentPath` any document path.

**Can I use it without Firestore?** Yes, see [Storage only](#storage-only).

**Why do I get a new URL each time?** Each upload gets a unique path, so caches never show a stale image. Use `upsert: true` with your own `path` on `SupabaseImageService` if you need a stable URL.

## Platforms

Android, iOS, macOS, Windows and Linux. **Web is not supported yet**: platform-specific code is isolated for a
future release (see [ARCHITECTURE.md](ARCHITECTURE.md)).

## More docs

- [CHANGELOG.md](CHANGELOG.md): what changed in each version
- [ARCHITECTURE.md](ARCHITECTURE.md): layers, platform seams and the plan for web
- [example/main.dart](example/main.dart): short usage example

## License

MIT, see [LICENSE](LICENSE).
