import 'dart:async';
import 'dart:io';

// A successful lookup is remembered briefly so a burst of operations (upload,
// delete, queue flush) does not repeat the DNS query every time.
final Map<String, DateTime> _lastReachable = {};
const _cacheFor = Duration(seconds: 20);

/// Whether [host] (the Supabase project host) can be resolved.
///
/// Checks the host the kit really talks to, not a third-party site that may be
/// blocked on the user's network. If the host is unknown, or the lookup fails
/// for an unexpected reason, it answers `true` and lets the request decide.
Future<bool> checkReachable(String? host) async {
  if (host == null || host.isEmpty) return true;

  final last = _lastReachable[host];
  if (last != null && DateTime.now().difference(last) < _cacheFor) return true;

  try {
    final result =
        await InternetAddress.lookup(host).timeout(const Duration(seconds: 5));
    final ok = result.isNotEmpty && result.first.rawAddress.isNotEmpty;
    if (ok) _lastReachable[host] = DateTime.now();
    return ok;
  } on SocketException {
    return false;
  } on TimeoutException {
    return false;
  } catch (_) {
    return true;
  }
}
