import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_image_kit/supabase_image_kit.dart';

void main() {
  group('pathFromUrl', () {
    const base = 'https://abc.supabase.co/storage/v1/object/public';

    test('extracts nested path', () {
      expect(
        SupabaseImageService.pathFromUrl(
            '$base/images/users/1/a.png', 'images'),
        'users/1/a.png',
      );
    });

    test('ignores query string and decodes spaces', () {
      expect(
        SupabaseImageService.pathFromUrl(
            '$base/images/my%20pic.png?t=1', 'images'),
        'my pic.png',
      );
    });

    test('returns null for another bucket or empty path', () {
      expect(SupabaseImageService.pathFromUrl('$base/other/a.png', 'images'),
          isNull);
      expect(
          SupabaseImageService.pathFromUrl('$base/images/', 'images'), isNull);
    });
  });

  group('pathFromUrl hardening', () {
    const base = 'https://abc.supabase.co/storage/v1/object/public';

    test('rejects a URL from another host when a host is expected', () {
      expect(
        SupabaseImageService.pathFromUrl(
          'https://evil.example.com/storage/v1/object/public/images/a.png',
          'images',
          expectedHost: 'abc.supabase.co',
        ),
        isNull,
      );
    });

    test('accepts the expected host (case-insensitive)', () {
      expect(
        SupabaseImageService.pathFromUrl(
          '$base/images/a.png',
          'images',
          expectedHost: 'ABC.supabase.co',
        ),
        'a.png',
      );
    });

    test('malformed percent-encoding never throws', () {
      expect(
        () =>
            SupabaseImageService.pathFromUrl('$base/images/%zz.png', 'images'),
        returnsNormally,
      );
    });
  });

  group('PendingDelete', () {
    test('old JSON (no document reference) still loads', () {
      final item = PendingDelete.fromJson({'bucket': 'images', 'url': 'u'});

      expect(item.documentPath, isNull);
      expect(item.needsVerification, isFalse);
      expect(item, const PendingDelete(bucket: 'images', url: 'u'));
    });

    test('JSON round trip keeps the document reference', () {
      const item = PendingDelete(
        bucket: 'images',
        url: 'u',
        documentPath: 'users/1',
        field: 'avatarUrl',
      );

      expect(PendingDelete.fromJson(item.toJson()), item);
      expect(item.needsVerification, isTrue);
    });

    test('notBefore survives JSON and is not part of the identity', () {
      final due = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      final item = PendingDelete(bucket: 'b', url: 'u', notBefore: due);

      expect(PendingDelete.fromJson(item.toJson()).notBefore, due);
      expect(item, const PendingDelete(bucket: 'b', url: 'u')); // same entry
    });

    test('memory store saves and loads', () async {
      final store = MemoryPendingDeleteStore();
      await store.save([const PendingDelete(bucket: 'b', url: 'u')]);

      expect(await store.load(), hasLength(1));
    });
  });

  group('generatePath', () {
    test('keeps folder and extension, and is unique', () {
      final file = File('/tmp/photo.jpg');
      final a = SupabaseImageService.generatePath(file, folder: 'avatars');
      final b = SupabaseImageService.generatePath(file, folder: 'avatars');

      expect(a, startsWith('avatars/'));
      expect(a, endsWith('.jpg'));
      expect(a, isNot(b));
    });

    test('no folder -> no leading slash', () {
      final path = SupabaseImageService.generatePath(File('x.png'));
      expect(path.startsWith('/'), isFalse);
    });
  });

  group('generatePathForName', () {
    test('uses only the extension and keeps the folder', () {
      final path = SupabaseImageService.generatePathForName(
        'blob:http://x/abc.PNG',
        folder: 'a/b',
      );
      expect(path, startsWith('a/b/'));
      expect(path, endsWith('.PNG'));
    });
  });

  group('ImageResult', () {
    test('fold picks the right branch', () {
      const ok = ImageOk<String>('url');
      const err = ImageErr<String>(NoInternetFailure());

      expect(ok.fold((_) => 'fail', (v) => v), 'url');
      expect(err.fold((f) => f.message, (_) => 'ok'), 'No internet connection');
      expect(ok.isOk, isTrue);
      expect(err.valueOrNull, isNull);
    });
  });
}
