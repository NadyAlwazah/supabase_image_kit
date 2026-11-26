/// An image that must still be deleted from Supabase.
///
/// When [documentPath] and [field] are set, the image *might* still be
/// referenced by that Firestore field (the outcome of a write was unknown).
/// The cleanup queue then checks the document before deleting anything.
class PendingDelete {
  /// Creates an entry for the image at [url] in [bucket].
  const PendingDelete({
    required this.bucket,
    required this.url,
    this.documentPath,
    this.field,
    this.notBefore,
  });

  /// Restores an entry saved with [toJson]. Entries saved by older versions
  /// (without a document reference) load fine.
  factory PendingDelete.fromJson(Map<String, dynamic> json) => PendingDelete(
        bucket: json['bucket'] as String,
        url: json['url'] as String,
        documentPath: json['documentPath'] as String?,
        field: json['field'] as String?,
        notBefore: json['notBefore'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(json['notBefore'] as int),
      );

  /// Supabase bucket that holds the image.
  final String bucket;

  /// Public URL of the image.
  final String url;

  /// Firestore document that might still point to the image, if any.
  final String? documentPath;

  /// Field of [documentPath] that might hold [url], if any.
  final String? field;

  /// Do not look at this entry before this moment, or `null` for "now".
  ///
  /// Used for writes whose outcome is not settled: a request that timed out on
  /// the client may still reach Firestore a little later, so the image is only
  /// judged after a grace period. Not part of the entry's identity (`==`).
  final DateTime? notBefore;

  /// Whether the document must be checked before the image is deleted.
  bool get needsVerification => documentPath != null && field != null;

  /// JSON form, for persisting.
  Map<String, dynamic> toJson() => {
        'bucket': bucket,
        'url': url,
        if (documentPath != null) 'documentPath': documentPath,
        if (field != null) 'field': field,
        if (notBefore != null)
          'notBefore': notBefore!.millisecondsSinceEpoch,
      };

  @override
  bool operator ==(Object other) =>
      other is PendingDelete &&
      other.bucket == bucket &&
      other.url == url &&
      other.documentPath == documentPath &&
      other.field == field;

  @override
  int get hashCode => Object.hash(bucket, url, documentPath, field);

  @override
  String toString() => 'PendingDelete($bucket, $url'
      '${needsVerification ? ', $documentPath#$field' : ''})';
}

/// Where the pending deletes are persisted.
///
/// Implementations should **throw** when they cannot read or write, so the
/// queue can tell the caller that an image was not saved. (A missing or
/// unreadable-as-JSON list is not an error: return an empty list.)
abstract class PendingDeleteStore {
  /// Returns the saved entries (empty if there are none).
  Future<List<PendingDelete>> load();

  /// Replaces the saved entries with [items].
  Future<void> save(List<PendingDelete> items);
}

/// Keeps the list in memory only (lost when the app closes). Used where no
/// file system is available, and handy in tests.
class MemoryPendingDeleteStore implements PendingDeleteStore {
  List<PendingDelete> _items = [];

  @override
  Future<List<PendingDelete>> load() async => List.of(_items);

  @override
  Future<void> save(List<PendingDelete> items) async => _items = List.of(items);
}
