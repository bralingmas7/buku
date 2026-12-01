import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../db.dart';
import 'backup_crypto_service.dart';
import 'backup_credential_service.dart';
import 'backup_status.dart';
import 'google_drive_service.dart';

class CloudAutoBackupService with WidgetsBindingObserver {
  CloudAutoBackupService._();

  static final CloudAutoBackupService instance =
      CloudAutoBackupService._();

  static const Duration _debounce = Duration(seconds: 3);
  static const Duration _retryDelay = Duration(minutes: 1);

  final Connectivity _connectivity = Connectivity();

  Timer? _timer;
  StreamSubscription<GoogleSignInAccount?>? _accountSubscription;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;

  bool _started = false;
  bool _running = false;

  bool _requestedWhileRunning = false;

  void start() {
    if (_started) return;
    _started = true;

    WidgetsBinding.instance.addObserver(this);

    BackupStatus.instance.driveDirty.addListener(_onDirtyChanged);

    _accountSubscription =
        GoogleDriveService.instance.accountChanges.listen(
      (account) {
        if (account != null) requestBackup();
      },
      onError: (Object error, StackTrace stack) {
        debugPrint('Auto backup: perubahan akun gagal: $error');
      },
    );

    _connectivitySubscription =
        _connectivity.onConnectivityChanged.listen(
      (results) {
        if (results.any((r) => r != ConnectivityResult.none)) {
          requestBackup();
        }
      },
      onError: (Object error, StackTrace stack) {
        debugPrint('Auto backup: koneksi berubah: $error');
      },
    );

    if (GoogleDriveService.instance.account != null) {
      requestBackup();
    }
  }

  void _onDirtyChanged() {
    if (BackupStatus.instance.driveDirty.value == true) {
      requestBackup();
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void requestBackup() {
    if (!_started ||
        BackupStatus.instance.driveDirty.value != true) {
      return;
    }

    _timer?.cancel();
    _timer = Timer(_debounce, () {
      _timer = null;
      unawaited(_run());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      requestBackup();
    }
  }

  Future<void> _run() async {
    if (_running) {
      _requestedWhileRunning = true;
      return;
    }

    if (BackupStatus.instance.driveDirty.value != true) return;

    if (GoogleDriveService.instance.account == null) return;

    _running = true;
    Duration? retryAfter;

    try {
      final connection = await _connectivity.checkConnectivity();

      if (!connection.any((r) => r != ConnectivityResult.none)) {
        return;
      }

      // Jangan mengganggu proses rotasi password yang belum selesai.
      final journal =
          await BackupCredentialService.instance.readRotationJournal();

      if (journal != null) {
        retryAfter = _retryDelay;
        return;
      }

      final password =
          await BackupCredentialService.instance.readPassword();

      if (password == null) {
        debugPrint(
          'Auto backup tertunda: password backup belum tersimpan.',
        );
        return;
      }

      if (password.runes.length <
          BackupCryptoService.minimumPasswordLength) {
        debugPrint(
          'Auto backup tertunda: password perlu diperbarui.',
        );
        return;
      }

      final revision = BackupStatus.instance.revision;

      final data = await AppDb.instance.exportBackup();

      final encrypted =
          await BackupCryptoService.instance.encryptBackup(
        data,
        password,
      );

      // Pastikan sesi masih aktif sebelum upload.
      if (GoogleDriveService.instance.account == null) return;

      await GoogleDriveService.instance.uploadEncryptedBackup(encrypted);

      await BackupStatus.instance.markDriveBackedUp(revision);

      if (BackupStatus.instance.driveDirty.value == true) {
        // Ada perubahan baru ketika upload berlangsung.
        retryAfter = _debounce;
      }

      debugPrint('Auto backup Google Drive berhasil.');
    } catch (error, stack) {
      debugPrint('Auto backup Google Drive gagal: $error');
      debugPrintStack(stackTrace: stack);
      retryAfter = _retryDelay;
    } finally {
      _running = false;

      final requested = _requestedWhileRunning;
      _requestedWhileRunning = false;

      if (BackupStatus.instance.driveDirty.value == true) {
        if (requested) {
          requestBackup();
        } else if (retryAfter != null) {
          _timer?.cancel();
          _timer = Timer(retryAfter, () {
            _timer = null;
            unawaited(_run());
          });
        }
      }
    }
  }
}
