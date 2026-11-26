import 'dart:developer';
import 'dart:io';
import 'dart:math' show Random;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'failure.dart';
import 'image_kit.dart';
import 'image_picker_helper.dart';
import 'platform/connectivity.dart';
import 'result.dart';

/// Returns whether the device can reach the internet. Pass your own to
/// [SupabaseImageService] to replace the built-in check.
typedef ConnectivityCheck = Future<bool> Function();

/// Uploads / deletes images in Supabase Storage.
///
/// Store the returned public URL in Firestore.
class SupabaseImageService {
  SupabaseImageService({
    SupabaseClient? client,
    ConnectivityCheck? connectivityCheck,
  })  : _injectedClient = client,
        _customConnectivityCheck = connectivityCheck;

  final SupabaseClient? _injectedClient;
  final ConnectivityCheck? _customConnectivityCheck;

  // Your own check if given; otherwise a lookup of the Supabase host (the
  // thing we actually need to reach), skipped where there is no `dart:io`.
  Future<bool> _hasInternet() =>
      (_customConnectivityCheck ?? () => checkReachable(_supabaseHost()))();

  /// Host of the Supabase project, or `null` if it cannot be determined.
  String? _supabaseHost() {
    try {
      // Builds the URL locally (no network): its host is the project host.
      final probe = _client.storage.from('_').getPublicUrl('_');
      final host = Uri.tryParse(probe)?.host;
      return host == null || host.isEmpty ? null : host;
    } catch (_) {
      return null;
    }
  }

  // Resolved lazily so the service can be created (e.g. Get.put) before
  // Supabase is initialized.
  SupabaseClient get _client => _injectedClient ?? Supabase.instance.client;

  ImageKitFailure? _notReady() =>
      _injectedClient == null && !SupabaseImageKit.isInitialized
          ? const NotInitializedFailure()
          : null;

  /// Uploads [file] and returns its public URL.
  ///
  /// If [path] is omitted a unique one is generated inside [folder].
  Future<ImageResult<String>> uploadImage({
    required File file,
    required String bucket,
    String? path,
    String folder = '',
    bool upsert = false,
  }) async {
    try {
      final notReady = _notReady();
      if (notReady != null) return ImageErr(notReady);

      if (!await _hasInternet()) {
        return const ImageErr(NoInternetFailure());
      }

      final objectPath = path ?? generatePath(file, folder: folder);
      final storage = _client.storage.from(bucket);

      await storage.upload(
        objectPath,
        file,
        fileOptions: FileOptions(upsert: upsert),
      );

      return ImageOk(storage.getPublicUrl(objectPath));
    } on StorageException catch (e) {
      return ImageErr(StorageFailure(e.message, statusCode: e.statusCode));
    } catch (e) {
      return ImageErr(UnknownFailure(e.toString()));
    }
  }

  /// Same as [uploadImage] but takes an [XFile] (what `image_picker`
  /// returns), which also works where there is no `dart:io` file system,
  /// such as Flutter web. The image is read as bytes.
  Future<ImageResult<String>> uploadXFile({
    required XFile file,
    required String bucket,
    String? path,
    String folder = '',
    bool upsert = false,
  }) async {
    try {
      final notReady = _notReady();
      if (notReady != null) return ImageErr(notReady);

      if (!await _hasInternet()) {
        return const ImageErr(NoInternetFailure());
      }

      final mime = file.mimeType;
      final name = _nameWithExtension(file.name, mime);
      final objectPath = path ?? generatePathForName(name, folder: folder);
      final storage = _client.storage.from(bucket);

      await storage.uploadBinary(
        objectPath,
        await file.readAsBytes(),
        fileOptions: FileOptions(
          upsert: upsert,
          contentType:
              mime != null && mime.isNotEmpty ? mime : _contentTypeFor(name),
        ),
      );

      return ImageOk(storage.getPublicUrl(objectPath));
    } on StorageException catch (e) {
      return ImageErr(StorageFailure(e.message, statusCode: e.statusCode));
    } catch (e) {
      return ImageErr(UnknownFailure(e.toString()));
    }
  }

  /// Deletes the object at [path] inside [bucket].
  Future<ImageResult<void>> deleteImage({
    required String bucket,
    required String path,
  }) async {
    try {
      final notReady = _notReady();
      if (notReady != null) return ImageErr(notReady);

      if (!await _hasInternet()) {
        return const ImageErr(NoInternetFailure());
      }

      await _client.storage.from(bucket).remove([path]);
      return const ImageOk<void>(null);
    } on StorageException catch (e) {
      log('Delete image failed: ${e.message}');
      return ImageErr(StorageFailure(e.message, statusCode: e.statusCode));
    } catch (e) {
      log('Delete image failed: $e');
      return ImageErr(UnknownFailure(e.toString()));
    }
  }

  /// Deletes an image using the public URL you stored in Firestore.
  ///
  /// The URL must belong to this Supabase project and to [bucket]; otherwise
  /// nothing is deleted and an [InvalidUrlFailure] is returned. Never throws.
  Future<ImageResult<void>> deleteImageByUrl({
    required String bucket,
    required String url,
  }) async {
    String? path;
    try {
      path = pathFromUrl(url, bucket, expectedHost: _supabaseHost());
    } catch (_) {
      path = null;
    }
    if (path == null) {
      return ImageErr(
        InvalidUrlFailure('URL is not from bucket "$bucket": $url'),
      );
    }
    return deleteImage(bucket: bucket, path: path);
  }

  /// Uploads [file], then deletes the image behind [oldUrl] (if any).
  ///
  /// The old image is only removed after the new one uploaded successfully,
  /// and a failure to delete it does not fail the whole operation.
  Future<ImageResult<String>> replaceImage({
    required File file,
    required String bucket,
    String? oldUrl,
    String folder = '',
  }) async {
    final result = await uploadImage(
      file: file,
      bucket: bucket,
      folder: folder,
    );

    if (result is ImageOk<String> && oldUrl != null && oldUrl.isNotEmpty) {
      await deleteImageByUrl(bucket: bucket, url: oldUrl);
    }
    return result;
  }

  /// Pick from [source] and upload in one call.
  ///
  /// Returns [CancelledFailure] if the user closed the picker.
  Future<ImageResult<String>> pickAndUpload({
    required ImageSource source,
    required String bucket,
    String folder = '',
    int imageQuality = 85,
    double? maxWidth,
    double? maxHeight,
  }) async {
    try {
      final picked = await pickXFile(
        source,
        imageQuality: imageQuality,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );
      if (picked == null) return const ImageErr(CancelledFailure());

      // No file system on web: upload the bytes. Native keeps the File path.
      if (kIsWeb) {
        return await uploadXFile(file: picked, bucket: bucket, folder: folder);
      }
      return await uploadImage(
        file: File(picked.path),
        bucket: bucket,
        folder: folder,
      );
    } catch (e) {
      return ImageErr(UnknownFailure(e.toString()));
    }
  }

  /// Builds a unique object path like `avatars/1732500000000000_k3f9a.jpg`.
  static String generatePath(File file, {String folder = ''}) =>
      generatePathForName(file.path, folder: folder);

  /// Like [generatePath], from a file name or path (only its extension is
  /// used). Works for [XFile.name] too.
  static String generatePathForName(String fileName, {String folder = ''}) {
    final name = '${DateTime.now().microsecondsSinceEpoch}'
        '_${Random().nextInt(1 << 20).toRadixString(36)}'
        '${p.extension(fileName)}';
    return folder.isEmpty ? name : '$folder/$name';
  }

  static String _contentTypeFor(String fileName) =>
      switch (p.extension(fileName).toLowerCase()) {
        '.jpg' || '.jpeg' => 'image/jpeg',
        '.png' => 'image/png',
        '.gif' => 'image/gif',
        '.webp' => 'image/webp',
        '.heic' => 'image/heic',
        '.bmp' => 'image/bmp',
        '.svg' => 'image/svg+xml',
        _ => 'application/octet-stream',
      };

  // A picked web image may have no extension in its name; take it from the
  // MIME type so the stored object keeps a proper one.
  static String _nameWithExtension(String name, String? mimeType) {
    if (p.extension(name).isNotEmpty || mimeType == null) return name;
    final ext = switch (mimeType.toLowerCase()) {
      'image/jpeg' => '.jpg',
      'image/png' => '.png',
      'image/gif' => '.gif',
      'image/webp' => '.webp',
      'image/heic' => '.heic',
      'image/bmp' => '.bmp',
      'image/svg+xml' => '.svg',
      _ => '',
    };
    return '$name$ext';
  }

  /// Extracts the object path from a Supabase public URL.
  ///
  /// `https://x.supabase.co/storage/v1/object/public/images/a/b.png`
  /// with bucket `images` -> `a/b.png`. Returns `null` if it doesn't match.
  ///
  /// If [expectedHost] is given, a URL from any other host is rejected, so a
  /// URL copied from another Supabase project can never delete files here.
  static String? pathFromUrl(
    String url,
    String bucket, {
    String? expectedHost,
  }) {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;

    if (expectedHost != null &&
        uri.host.toLowerCase() != expectedHost.toLowerCase()) {
      return null;
    }

    final marker = '/object/public/$bucket/';
    final index = uri.path.indexOf(marker);
    if (index == -1) return null;

    final String path;
    try {
      path = Uri.decodeComponent(uri.path.substring(index + marker.length));
    } catch (_) {
      return null; // malformed percent-encoding
    }
    if (path.isEmpty || path.split('/').contains('..')) return null;
    return path;
  }
}
