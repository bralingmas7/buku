import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SessionDiagnosticService with WidgetsBindingObserver {
  SessionDiagnosticService._();

  static final SessionDiagnosticService instance =
      SessionDiagnosticService._();

  static const String _logKey = 'session_diagnostic_log_v1';
  static const String _activeKey = 'session_diagnostic_active_v1';

  static const int _maxLines = 600;
  static const int _maxCharacters = 90000;

  late SharedPreferences _preferences;

  Future<void> _writeQueue = Future<void>.value();

  String _log = '';
  bool _started = false;

  Future<void> start() async {
    if (_started) return;

    _started = true;
    WidgetsBinding.instance.addObserver(this);

    try {
      _preferences = await SharedPreferences.getInstance();
      _log = _preferences.getString(_logKey) ?? '';

      final previousActive =
          await _preferences.getBool(_activeKey) ?? false;

      if (previousActive) {
        await record(
          'PREVIOUS_SESSION_NO_FINAL_MARKER',
          'Sesi sebelumnya tidak sempat menulis penanda akhir.',
        );
      } else {
        await record(
          'PREVIOUS_SESSION_MARKED_INACTIVE',
          'Penanda sesi sebelumnya tidak aktif.',
        );
      }

      await _preferences.setBool(_activeKey, true);

      await record(
        'APP_START',
        'Aplikasi dibuka. Diagnostik otomatis aktif.',
      );
    } catch (_) {
      // Diagnostik tidak boleh menghalangi aplikasi berjalan.
    }
  }

  Future<void> record(String event, [String detail = '']) {
    final now = DateTime.now().toLocal().toIso8601String();

    final safeEvent = event.replaceAll(RegExp(r'[\r\n]'), ' ');
    final safeDetail = detail.replaceAll(RegExp(r'[\r\n]'), ' ');

    final line = '$now | $safeEvent'
        '${safeDetail.isEmpty ? '' : ' | $safeDetail'}';

    _log = '$_log$line\n';

    final lines = _log.trimRight().split('\n');

    if (lines.length > _maxLines) {
      _log = '${lines.sublist(lines.length - _maxLines).join('\n')}\n';
    }

    if (_log.length > _maxCharacters) {
      _log = _log.substring(_log.length - _maxCharacters);
    }

    _writeQueue = _writeQueue.then((_) async {
      try {
        await _preferences.setString(_logKey, _log);
      } catch (_) {
        // Tidak mengganggu fungsi utama aplikasi.
      }
    });

    return _writeQueue;
  }

  Future<String> readLog() async {
    try {
      await _writeQueue;
      _log = await _preferences.getString(_logKey) ?? _log;
    } catch (_) {}

    return _log;
  }

  Future<void> clearLog() async {
    await _writeQueue;

    _log = '';
    await _preferences.remove(_logKey);

    await record(
      'LOG_CLEARED',
      'Log lama dihapus melalui Pengaturan.',
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(record('APP_LIFECYCLE', state.name));

    if (state == AppLifecycleState.detached) {
      unawaited(_markInactive());
    }
  }

  Future<void> _markInactive() async {
    try {
      await record(
        'APP_DETACHED',
        'Flutter menerima status detached.',
      );

      await _writeQueue;
      await _preferences.setBool(_activeKey, false);
    } catch (_) {}
  }
}
