/// Base class for every error the package can return.
///
/// It is `sealed`, so a `switch` over it is checked for completeness:
///
/// ```dart
/// switch (failure) {
///   case NoInternetFailure():
///   case CancelledFailure():
///   case InvalidUrlFailure():
///   case StorageFailure():
///   case FirestoreFailure():
///   case NotInitializedFailure():
///   case UnknownFailure():
/// }
/// ```
sealed class ImageKitFailure {
  /// Creates a failure with a human-readable [message].
  const ImageKitFailure(this.message);

  /// What went wrong, in English. Meant for logs; show your own text to users.
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// The device has no internet connection.
final class NoInternetFailure extends ImageKitFailure {
  /// Creates the failure.
  const NoInternetFailure() : super('No internet connection');
}

/// The user closed the picker without choosing an image.
final class CancelledFailure extends ImageKitFailure {
  /// Creates the failure.
  const CancelledFailure() : super('No image selected');
}

/// The given URL does not point to an object in the expected bucket (or not
/// to this Supabase project).
final class InvalidUrlFailure extends ImageKitFailure {
  /// Creates the failure.
  const InvalidUrlFailure(super.message);
}

/// Supabase Storage rejected the request (policy, missing bucket, ...).
final class StorageFailure extends ImageKitFailure {
  /// Creates the failure.
  const StorageFailure(
    super.message, {
    this.statusCode,
    this.orphanedImageUrl,
    this.uncertainImageUrl,
    this.cleanupQueued = false,
  });

  /// HTTP status reported by Supabase Storage, when there is one.
  final String? statusCode;

  /// Set when the operation left an image in Supabase that is no longer
  /// referenced by Firestore. Delete it later with `deleteImageByUrl`
  /// (unless [cleanupQueued] is `true`: then it is done for you).
  final String? orphanedImageUrl;

  /// Set when clearing the Firestore field failed in a way that does not tell
  /// whether it was applied, and the server could not be asked. The image was
  /// **kept** because the document may still point to it. See
  /// [FirestoreFailure.uncertainImageUrl].
  final String? uncertainImageUrl;

  /// `true` if the leftover image ([orphanedImageUrl] / [uncertainImageUrl])
  /// was saved in the on-device cleanup queue and will be handled
  /// automatically. `false` means it could not be saved (or there is no
  /// leftover image): keep the URL yourself if you need it.
  final bool cleanupQueued;
}

/// Firestore read/write failed (permission denied, bad document path, ...).
final class FirestoreFailure extends ImageKitFailure {
  /// Creates the failure.
  const FirestoreFailure(
    super.message, {
    this.code,
    this.orphanedImageUrl,
    this.uncertainImageUrl,
    this.cleanupQueued = false,
  });

  /// Firebase error code, or `timeout` if the write did not finish in time.
  final String? code;

  /// Set only when the rollback itself failed (e.g. no connection), so the
  /// freshly uploaded image is still in Supabase. Delete it later with
  /// `deleteImageByUrl` (unless [cleanupQueued] is `true`). `null` means the
  /// rollback succeeded.
  final String? orphanedImageUrl;

  /// Set when the write failed in a way that does not tell whether Firestore
  /// applied it (timeout, lost connection). The image was **kept**, because
  /// the request may still reach the server. When [cleanupQueued] is `true` it
  /// is checked automatically after a grace period: deleted if the document
  /// does not use it, kept if it does. Do not delete it yourself.
  final String? uncertainImageUrl;

  /// `true` if the leftover image ([orphanedImageUrl] / [uncertainImageUrl])
  /// was saved in the on-device cleanup queue and will be handled
  /// automatically. `false` means it could not be saved (or there is no
  /// leftover image): keep the URL yourself if you need it.
  final bool cleanupQueued;
}

/// Supabase was not initialized before using the kit.
final class NotInitializedFailure extends ImageKitFailure {
  /// Creates the failure.
  const NotInitializedFailure()
      : super(
          'Supabase is not initialized. Call SupabaseImageKit.initialize('
          'supabaseUrl: ..., publishableKey: ...) in main() first.',
        );
}

/// Anything else.
final class UnknownFailure extends ImageKitFailure {
  /// Creates the failure.
  const UnknownFailure(super.message);
}
