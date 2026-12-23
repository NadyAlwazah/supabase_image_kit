/// Pick an image, upload it to Supabase Storage and keep only its URL in
/// Firestore, with rollback and automatic cleanup of leftover files.
///
/// Start with [FirestoreImageService]; use [SupabaseImageService] if you only
/// need Storage. Call [SupabaseImageKit.initialize] once in `main()`.
library;

// Re-exported so apps need no direct image_picker import for the basics.
export 'package:image_picker/image_picker.dart' show ImageSource, XFile;

// Results and failures.
export 'src/failure.dart';
export 'src/result.dart';

// Setup and services.
export 'src/firestore_image_service.dart' show FirestoreImageService;
export 'src/image_kit.dart' show SupabaseImageKit;
export 'src/supabase_image_service.dart'
    show ConnectivityCheck, SupabaseImageService;

// Helpers for working with picked / local files (native platforms).
export 'src/image_picker_helper.dart' show pickImage, pickXFile;
export 'src/local_image_store.dart' show deleteLocalImage, persistImage;

// Extension points: plug in another document backend or another place to keep
// the cleanup list (and use them in tests).
export 'src/document_store.dart'
    show
        AtomicImageDocumentStore,
        FirestoreDocumentStore,
        ImageDocumentStore,
        VerifiableDocumentStore;
export 'src/orphan_cleanup_queue.dart' show OrphanCleanupQueue;
export 'src/pending_delete.dart'
    show MemoryPendingDeleteStore, PendingDelete, PendingDeleteStore;
