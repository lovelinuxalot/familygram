import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth.dart';

const _kDebugInfoKey = 'debug_info';

// Per-device "debug info" switch from the admin panel. Screens show the data
// only when me.isAdmin is also true. See docs/design/2026-12-29-admin-debug-info.md.
class DebugInfoController extends StateNotifier<bool> {
  DebugInfoController(this._ref) : super(false) {
    _load();
  }
  final Ref _ref;
  bool _touched = false;

  Future<void> _load() async {
    try {
      final v = await _ref.read(secureStorageProvider).read(key: _kDebugInfoKey);
      // A tap before the read completes wins over the stored value.
      if (!_touched && mounted) state = v == '1';
    } catch (_) {}
  }

  Future<void> set(bool on) async {
    _touched = true;
    state = on;
    try {
      final storage = _ref.read(secureStorageProvider);
      on ? await storage.write(key: _kDebugInfoKey, value: '1') : await storage.delete(key: _kDebugInfoKey);
    } catch (_) {}
  }
}

final debugInfoProvider = StateNotifierProvider<DebugInfoController, bool>((ref) => DebugInfoController(ref));

// True when this device shows debug info: an admin with the switch on.
final showDebugInfoProvider = Provider<bool>(
  (ref) => (ref.watch(authProvider).me?.isAdmin ?? false) && ref.watch(debugInfoProvider),
);
