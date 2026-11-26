import 'dart:io';

import 'package:image_picker/image_picker.dart';

/// Opens the camera or gallery and returns the chosen image as an [XFile]
/// (works on every platform, including those without `dart:io`), or `null`
/// if the user cancelled.
Future<XFile?> pickXFile(
  ImageSource source, {
  int imageQuality = 85,
  double? maxWidth,
  double? maxHeight,
}) =>
    ImagePicker().pickImage(
      source: source,
      imageQuality: imageQuality,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );

/// Opens the camera or gallery and returns the chosen image,
/// or `null` if the user cancelled.
///
/// Native platforms only: the result is a `dart:io` [File]. Use [pickXFile]
/// where there is no file system.
Future<File?> pickImage(
  ImageSource source, {
  int imageQuality = 85,
  double? maxWidth,
  double? maxHeight,
}) async {
  final image = await pickXFile(
    source,
    imageQuality: imageQuality,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );

  if (image == null) return null;

  return File(image.path);
}
