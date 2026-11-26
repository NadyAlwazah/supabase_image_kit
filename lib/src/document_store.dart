import 'package:cloud_firestore/cloud_firestore.dart';

/// The few Firestore operations [FirestoreImageService] needs.
///
/// The default implementation is [FirestoreDocumentStore]; having it as an
/// interface keeps the rollback logic testable without Firebase.
abstract class ImageDocumentStore {
  /// Returns the string stored in [field], or `null` if missing/not a string.
  Future<String?> readStringField(String documentPath, String field);

  /// Merge-writes [data] (document is created if missing).
  ///
  /// Must fail when offline instead of queueing the write.
  Future<void> mergeFields(String documentPath, Map<String, dynamic> data);

  /// Removes [field] from the document (no-op if the document is missing).
  Future<void> removeField(String documentPath, String field);
}

/// Optional extension of [ImageDocumentStore]: a read that must come from the
/// server, never from the local cache.
///
/// Used to find out whether a write whose result was lost (timeout, dropped
/// connection) was actually applied. Stores that do not implement it are
/// checked with [ImageDocumentStore.readStringField] instead.
abstract class VerifiableDocumentStore {
  /// Like [ImageDocumentStore.readStringField], but throws if the server
  /// cannot be reached.
  Future<String?> readStringFieldFromServer(String documentPath, String field);
}

/// Reads [field] as fresh as the [store] allows (server when supported).
Future<String?> readFieldForVerification(
  ImageDocumentStore store,
  String documentPath,
  String field,
) =>
    store is VerifiableDocumentStore
        ? (store as VerifiableDocumentStore)
            .readStringFieldFromServer(documentPath, field)
        : store.readStringField(documentPath, field);

/// The default [ImageDocumentStore], backed by Cloud Firestore.
class FirestoreDocumentStore
    implements ImageDocumentStore, VerifiableDocumentStore {
  /// Uses [firestore], or `FirebaseFirestore.instance` when omitted.
  FirestoreDocumentStore([FirebaseFirestore? firestore])
      : _injected = firestore;

  final FirebaseFirestore? _injected;

  // Lazy, so the service can be created before Firebase is initialized.
  FirebaseFirestore get _db => _injected ?? FirebaseFirestore.instance;

  static String? _stringOf(
    DocumentSnapshot<Map<String, dynamic>> snap,
    String field,
  ) {
    final value = snap.data()?[field];
    return value is String && value.isNotEmpty ? value : null;
  }

  @override
  Future<String?> readStringField(String documentPath, String field) async =>
      _stringOf(await _db.doc(documentPath).get(), field);

  @override
  Future<String?> readStringFieldFromServer(
    String documentPath,
    String field,
  ) async =>
      _stringOf(
        await _db
            .doc(documentPath)
            .get(const GetOptions(source: Source.server)),
        field,
      );

  @override
  Future<void> mergeFields(String documentPath, Map<String, dynamic> data) {
    // A transaction is NOT queued while offline: it fails right away. A plain
    // set() would stay in Firestore's offline queue and could be applied
    // later, after the caller already rolled back and reported a failure.
    final ref = _db.doc(documentPath);
    return _db.runTransaction((tx) async {
      tx.set(ref, data, SetOptions(merge: true));
    }, maxAttempts: 1);
  }

  @override
  Future<void> removeField(String documentPath, String field) async {
    final ref = _db.doc(documentPath);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(ref);
      if (snap.exists) tx.update(ref, {field: FieldValue.delete()});
    }, maxAttempts: 1);
  }
}
