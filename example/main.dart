// ignore_for_file: avoid_print
// The developer chooses: the Supabase bucket and the Firestore document path.
import 'dart:io';

import 'package:supabase_image_kit/supabase_image_kit.dart';

// Call once in main(), after Firebase.initializeApp():
//
//   await SupabaseImageKit.initialize(
//     supabaseUrl: const String.fromEnvironment('SUPABASE_URL'),
//     publishableKey: const String.fromEnvironment('SUPABASE_KEY'),
//   );

final images = FirestoreImageService();

// Change a user's avatar: image -> Supabase bucket "images",
// URL -> Firestore document "users/<uid>" (field "avatarUrl").
Future<void> changeAvatar(String uid) async {
  final result = await images.pickUploadAndSave(
    source: ImageSource.gallery,
    bucket: 'images',
    documentPath: 'users/$uid',
    field: 'avatarUrl',
    folder: 'avatars/$uid',
  );

  result.fold(
    (failure) => print('Failed: ${describe(failure)}'),
    (url) => print('Saved: $url'),
  );
}

// Save the image together with other data in one document.
Future<void> addProduct(String productId, File file) async {
  await images.uploadAndSave(
    file: file,
    bucket: 'images',
    documentPath: 'stores/store1/products/$productId',
    folder: 'products/$productId',
    extraData: {'name': 'Shoes', 'price': 49.9},
  );
}

// Remove the image from Supabase and the field from Firestore.
Future<void> removeAvatar(String uid) => images.deleteAndClear(
      bucket: 'images',
      documentPath: 'users/$uid',
      field: 'avatarUrl',
    );

// Turn a failure into text for the user.
String describe(ImageKitFailure failure) => switch (failure) {
      NoInternetFailure() => 'No connection. Try again later.',
      CancelledFailure() => 'No image selected.',
      FirestoreFailure(:final uncertainImageUrl)
          when uncertainImageUrl != null =>
        'Could not confirm the save. Check again in a moment.',
      FirestoreFailure() => 'Could not save the image.',
      StorageFailure() => 'Could not upload the image.',
      InvalidUrlFailure() ||
      NotInitializedFailure() ||
      UnknownFailure() =>
        failure.message,
    };
