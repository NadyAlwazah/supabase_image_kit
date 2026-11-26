import 'package:supabase_flutter/supabase_flutter.dart';

/// One-line setup: the developer supplies his own Supabase URL and key.
///
/// Skip this if you already call `Supabase.initialize(...)` yourself.
class SupabaseImageKit {
  const SupabaseImageKit._();

  /// Initializes Supabase with the developer's own project credentials.
  ///
  /// [publishableKey] is the project's publishable key; the legacy
  /// `anon` key works too. Safe to call more than once.
  static Future<void> initialize({
    required String supabaseUrl,
    required String publishableKey,
  }) async {
    if (isInitialized) return;
    await Supabase.initialize(url: supabaseUrl, publishableKey: publishableKey);
  }

  /// Whether Supabase has been initialized (by this kit or by the app).
  static bool get isInitialized {
    try {
      // Throws if Supabase.initialize() has not been called yet.
      // ignore: unnecessary_statements
      Supabase.instance.client;
      return true;
    } catch (_) {
      return false;
    }
  }
}
