import 'failure.dart';

/// A minimal Either-like result (no external dependency needed).
///
/// Either an [ImageOk] holding a value, or an [ImageErr] holding an
/// [ImageKitFailure]:
///
/// ```dart
/// final text = result.fold(
///   (failure) => 'Failed: ${failure.message}',
///   (url) => 'Saved $url',
/// );
/// ```
sealed class ImageResult<T> {
  /// Base constructor for the two result types.
  const ImageResult();

  /// `true` for [ImageOk].
  bool get isOk => this is ImageOk<T>;

  /// The value on success, `null` on failure.
  T? get valueOrNull => switch (this) {
        ImageOk<T>(:final value) => value,
        ImageErr<T>() => null,
      };

  /// The failure, or `null` on success.
  ImageKitFailure? get failureOrNull => switch (this) {
        ImageOk<T>() => null,
        ImageErr<T>(:final failure) => failure,
      };

  /// Calls [onSuccess] with the value, or [onFailure] with the failure, and
  /// returns what that function returns.
  R fold<R>(
    R Function(ImageKitFailure failure) onFailure,
    R Function(T value) onSuccess,
  ) =>
      switch (this) {
        ImageOk<T>(:final value) => onSuccess(value),
        ImageErr<T>(:final failure) => onFailure(failure),
      };
}

/// A successful result.
final class ImageOk<T> extends ImageResult<T> {
  /// Wraps [value].
  const ImageOk(this.value);

  /// The result of the operation (for uploads: the public image URL).
  final T value;
}

/// A failed result.
final class ImageErr<T> extends ImageResult<T> {
  /// Wraps [failure].
  const ImageErr(this.failure);

  /// What went wrong.
  final ImageKitFailure failure;
}
