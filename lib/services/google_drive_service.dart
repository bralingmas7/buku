import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:extension_google_sign_in_as_googleapis_auth/extension_google_sign_in_as_googleapis_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:shared_preferences/shared_preferences.dart';

import 'session_diagnostic_service.dart';

class GoogleDriveService {
  GoogleDriveService._();

  static final GoogleDriveService instance = GoogleDriveService._();

  static const String _serverClientId =
      '83176740993-ughbfdiak2v3mq31prsfpae7pffkaku7.apps.googleusercontent.com';

  static const List<String> _scopes = [
    'https://www.googleapis.com/auth/drive.file',
  ];

  static const String _backupFormat =
      'buku_utang_warung_encrypted_backup';

  static const int _backupVersion = 1;
  static const int _maximumBackupBytes = 100 * 1024 * 1024;

  final GoogleSignIn _google = GoogleSignIn.instance;
  final SharedPreferencesAsync _preferences = SharedPreferencesAsync();
  static const String _savedAccountEmailKey = 'google_drive_saved_email';
  Future<void>? _initialization;
  Future<GoogleSignInAccount?>? _restoreInFlight;
  GoogleSignInAccount? _account;
  StreamSubscription<GoogleSignInAuthenticationEvent>? _authSubscription;

  final StreamController<GoogleSignInAccount?> _accountChanges =
      StreamController<GoogleSignInAccount?>.broadcast();

  GoogleSignInAccount? get account => _account;
  Stream<GoogleSignInAccount?> get accountChanges =>
      _accountChanges.stream;

  void _setAccount(GoogleSignInAccount? account) {
    _account = account;
    _accountChanges.add(account);
  }

  Future<void> initialize() {
    return _initialization ??= _initialize();
  }

  Future<void> _initialize() async {
    await SessionDiagnosticService.instance.record('GOOGLE_INITIALIZE_START');
    await _google.initialize(serverClientId: _serverClientId);
    await SessionDiagnosticService.instance.record('GOOGLE_INITIALIZE_OK');

    _authSubscription ??= _google.authenticationEvents.listen(
      (event) {
        if (event is GoogleSignInAuthenticationEventSignIn) {
          unawaited(SessionDiagnosticService.instance.record('GOOGLE_AUTH_EVENT', 'SIGN_IN'));
          _restoreDiagnostic = 'AUTH_EVENT_SIGN_IN';
          _setAccount(event.user);
        } else if (event is GoogleSignInAuthenticationEventSignOut) {
          unawaited(SessionDiagnosticService.instance.record('GOOGLE_AUTH_EVENT', 'SIGN_OUT'));
          _restoreDiagnostic = 'AUTH_EVENT_SIGN_OUT';
          _setAccount(null);
        }
      },
      onError: (Object error, StackTrace stack) {
        unawaited(SessionDiagnosticService.instance.record('GOOGLE_AUTH_STREAM_ERROR', error.runtimeType.toString()));
        _accountChanges.addError(error, stack);
      },
    );
  }

  String _restoreDiagnostic = 'BELUM_DIPERIKSA';

  String get restoreDiagnostic => _restoreDiagnostic;

  Future<String?> loadSavedAccountEmail() =>
      _preferences.getString(_savedAccountEmailKey);

  Future<GoogleSignInAccount?> restoreAccount() async {
    final active = _account;
    if (active != null) {
      _restoreDiagnostic = 'SESSION_ACTIVE';
      return active;
    }

    final pending = _restoreInFlight;
    if (pending != null) return pending;

    final future = _restoreAccountOnce();
    _restoreInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_restoreInFlight, future)) {
        _restoreInFlight = null;
      }
    }
  }

  Future<GoogleSignInAccount?> _restoreAccountOnce() async {
    unawaited(SessionDiagnosticService.instance.record('GOOGLE_RESTORE_START'));
    _restoreDiagnostic = 'INITIALIZING';
    await initialize();

    if (_account != null) {
      _restoreDiagnostic = 'SESSION_ACTIVE';
      return _account;
    }

    _restoreDiagnostic = 'ATTEMPTING_LIGHTWEIGHT_AUTH';
    unawaited(SessionDiagnosticService.instance.record('GOOGLE_LIGHTWEIGHT_ATTEMPT'));

    try {
      final attempt = _google.attemptLightweightAuthentication(
      );

      if (attempt == null) {
        unawaited(SessionDiagnosticService.instance.record('GOOGLE_LIGHTWEIGHT_RESULT', 'NOT_AVAILABLE'));
        _restoreDiagnostic = 'LIGHTWEIGHT_NOT_AVAILABLE';
        return null;
      }

      final restored = await attempt;

      if (restored == null) {
        unawaited(SessionDiagnosticService.instance.record('GOOGLE_LIGHTWEIGHT_RESULT', 'NULL_NO_SESSION'));
        _restoreDiagnostic = 'NO_ACTIVE_SESSION';
        return _account;
      }

      _setAccount(restored);
      unawaited(SessionDiagnosticService.instance.record('GOOGLE_LIGHTWEIGHT_RESULT', 'RESTORED'));
      _restoreDiagnostic = 'LIGHTWEIGHT_RESTORED';
      return restored;
    } catch (e) {
      unawaited(SessionDiagnosticService.instance.record('GOOGLE_LIGHTWEIGHT_ERROR', e.runtimeType.toString()));
      _restoreDiagnostic = 'LIGHTWEIGHT_ERROR: ${e.runtimeType}';
      return null;
    }
  }

  Future<T> _withDriveApi<T>(
    Future<T> Function(drive.DriveApi api) action,
  ) async {
    final currentAccount = _account;

    if (currentAccount == null) {
      throw StateError(
        'Sesi Google belum aktif. Hubungkan ulang Google Drive terlebih dahulu.',
      );
    }

    final authorizationClient = currentAccount.authorizationClient;
    final authorization =
        await authorizationClient.authorizationForScopes(_scopes) ??
        await authorizationClient.authorizeScopes(_scopes);

    final client = authorization.authClient(scopes: _scopes);

    try {
      final api = drive.DriveApi(client);
      return await action(api);
    } finally {
      client.close();
    }
  }

  void _validateEncryptedFile(List<int> bytes) {
    if (bytes.isEmpty || bytes.length > _maximumBackupBytes) {
      throw const FormatException('Ukuran backup tidak valid.');
    }

    try {
      final decoded = jsonDecode(utf8.decode(bytes));

      if (decoded is! Map<String, dynamic> ||
          decoded['format'] != _backupFormat ||
          decoded['version'] != _backupVersion ||
          decoded['cipher'] != 'AES-256-GCM' ||
          decoded['kdf'] != 'PBKDF2-HMAC-SHA256' ||
          decoded['iterations'] != 310000 ||
          decoded['salt'] is! String ||
          decoded['nonce'] is! String ||
          decoded['ciphertext'] is! String ||
          decoded['mac'] is! String) {
        throw const FormatException(
          'File bukan backup terenkripsi Buku Utang Warung.',
        );
      }
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Isi file backup tidak valid.');
    }
  }

  Future<List<drive.File>> _listAllEncryptedBackups(
    drive.DriveApi api,
  ) async {
    final results = <drive.File>[];
    String? pageToken;

    do {
      final response = await api.files.list(
        q: "trashed = false and "
            "appProperties has { key='app' and "
            "value='buku_utang_warung' }",
        spaces: 'drive',
        pageSize: 100,
        pageToken: pageToken,
        orderBy: 'modifiedTime desc',
        $fields: 'nextPageToken,files(id,name,mimeType,size,createdTime,modifiedTime)',
      );

      results.addAll(response.files ?? <drive.File>[]);
      pageToken = response.nextPageToken;
    } while (pageToken != null);

    return results;
  }

  // Membuat versi backup baru tanpa menimpa backup lama.
  Future<drive.File> createEncryptedBackupVersion(
    List<int> encryptedBytes,
  ) async {
    _validateEncryptedFile(encryptedBytes);

    return _withDriveApi((api) async {
      final metadata = drive.File()
        ..name = 'backup_buku_utang_warung.buwbackup'
        ..mimeType = 'application/octet-stream'
        ..appProperties = {
          'app': 'buku_utang_warung_staging',
          'format': 'encrypted_backup_staging',
          'version': '1',
        };

      final media = drive.Media(
        Stream<List<int>>.value(encryptedBytes),
        encryptedBytes.length,
      );

      final uploaded = await api.files.create(
        metadata,
        uploadMedia: media,
        $fields: 'id,name,mimeType,size,createdTime,modifiedTime',
      );

      if (uploaded.id == null || uploaded.id!.isEmpty) {
        throw StateError('ID backup baru tidak ditemukan.');
      }

      return uploaded;
    });
  }

  // Memindahkan backup lama/versi gagal ke sampah, bukan menghapus permanen.
  // Mengaktifkan staging setelah file baru lolos verifikasi.
  Future<void> activateEncryptedBackupVersion(String fileId) async {
    if (fileId.trim().isEmpty) {
      throw ArgumentError('ID file backup kosong.');
    }

    await _withDriveApi((api) async {
      await api.files.update(
        drive.File()
          ..appProperties = {
            'app': 'buku_utang_warung',
            'format': 'encrypted_backup',
            'version': '1',
          },
        fileId,
        $fields: 'id,appProperties',
      );
    });
  }

  // Mengembalikan file aktif ke status staging.
  // Dipakai saat aktivasi gagal atau hasil aktivasi tidak pasti.
  Future<void> deactivateEncryptedBackupVersion(String fileId) async {
    if (fileId.trim().isEmpty) {
      throw ArgumentError('ID file backup kosong.');
    }

    await _withDriveApi((api) async {
      await api.files.update(
        drive.File()
          ..appProperties = {
            'app': 'buku_utang_warung_staging',
            'format': 'encrypted_backup_staging',
            'version': '1',
          },
        fileId,
        $fields: 'id,appProperties',
      );
    });
  }

  // Membaca status file berdasarkan ID untuk memastikan hasil
  // aktivasi atau pemindahan ke sampah benar-benar terjadi.
  Future<drive.File> getEncryptedBackupMetadata(String fileId) async {
    if (fileId.trim().isEmpty) {
      throw ArgumentError('ID file backup kosong.');
    }

    return _withDriveApi((api) async {
      final response = await api.files.get(
        fileId,
        $fields: 'id,name,appProperties,trashed,modifiedTime',
      );

      if (response is! drive.File) {
        throw StateError(
          'Google Drive tidak mengembalikan metadata file.',
        );
      }

      return response;
    });
  }

  Future<void> trashEncryptedBackup(String fileId) async {
    if (fileId.trim().isEmpty) {
      throw ArgumentError('ID file backup kosong.');
    }

    await _withDriveApi((api) async {
      await api.files.update(
        drive.File()..trashed = true,
        fileId,
        $fields: 'id,trashed',
      );
    });
  }

  Future<drive.File> uploadEncryptedBackup(
    List<int> encryptedBytes,
  ) async {
    _validateEncryptedFile(encryptedBytes);

    final existing = await _withDriveApi(
      (api) => _listAllEncryptedBackups(api),
    );

    final uploaded = await createEncryptedBackupVersion(encryptedBytes);
    final newFileId = uploaded.id;

    if (newFileId == null || newFileId.isEmpty) {
      throw StateError('ID backup staging tidak tersedia.');
    }

    final downloaded = await downloadEncryptedBackup(newFileId);
    _validateEncryptedFile(downloaded);

    if (utf8.decode(downloaded) != utf8.decode(encryptedBytes)) {
      throw StateError(
        'Verifikasi backup staging gagal. Backup lama tetap dipertahankan.',
      );
    }

    await activateEncryptedBackupVersion(newFileId);

    final activated = await getEncryptedBackupMetadata(newFileId);

    if (activated.trashed == true ||
        activated.appProperties?['app'] != 'buku_utang_warung' ||
        activated.appProperties?['format'] != 'encrypted_backup' ||
        activated.appProperties?['version'] != '1') {
      throw StateError(
        'Aktivasi backup baru belum terverifikasi. Backup lama tetap dipertahankan.',
      );
    }

    for (final oldFile in existing) {
      final oldId = oldFile.id;
      if (oldId == null || oldId.isEmpty || oldId == newFileId) {
        continue;
      }

      try {
        await trashEncryptedBackup(oldId);
        final status = await getEncryptedBackupMetadata(oldId);
        if (status.trashed != true) continue;
      } catch (_) {
        // Backup baru tetap aktif meskipun pembersihan lama gagal.
      }
    }

    return uploaded;
  }

  Future<List<drive.File>> listEncryptedBackups() async {
    return _withDriveApi((api) async {
      final results = await _listAllEncryptedBackups(api);
      // Restore UI exposes only the latest canonical backup.
      return results.isEmpty ? <drive.File>[] : <drive.File>[results.first];
    });
  }

  Future<Uint8List> downloadEncryptedBackup(String fileId) async {
    if (fileId.trim().isEmpty) {
      throw ArgumentError('ID file backup kosong.');
    }

    return _withDriveApi((api) async {
      final response = await api.files.get(
        fileId,
        downloadOptions: drive.DownloadOptions.fullMedia,
      );

      if (response is! drive.Media) {
        throw StateError('Google Drive tidak mengembalikan isi file.');
      }

      final builder = BytesBuilder(copy: false);

      await for (final chunk in response.stream) {
        builder.add(chunk);

        if (builder.length > _maximumBackupBytes) {
          throw const FormatException(
            'File backup melebihi batas ukuran 100 MB.',
          );
        }
      }

      final bytes = builder.takeBytes();
      _validateEncryptedFile(bytes);

      return bytes;
    });
  }

  Future<String> connectAndTest() async {
    await initialize();

    if (!_google.supportsAuthenticate()) {
      throw Exception('Metode login tidak didukung pada perangkat ini.');
    }

    unawaited(SessionDiagnosticService.instance.record('GOOGLE_MANUAL_AUTH_START'));
    late final GoogleSignInAccount account;
    try {
      account = await _google.authenticate();
      unawaited(SessionDiagnosticService.instance.record('GOOGLE_MANUAL_AUTH_ACCOUNT_SELECTED'));
    } catch (e) {
      unawaited(SessionDiagnosticService.instance.record('GOOGLE_MANUAL_AUTH_ERROR', e.runtimeType.toString()));
      rethrow;
    }

    final authorizationClient = account.authorizationClient;
    final authorization =
        await authorizationClient.authorizationForScopes(_scopes) ??
        await authorizationClient.authorizeScopes(_scopes);

    final client = authorization.authClient(scopes: _scopes);

    try {
      final api = drive.DriveApi(client);

      await api.files.list(
        pageSize: 1,
        $fields: 'files(id,name)',
      );
    } finally {
      client.close();
    }

    _setAccount(account);
    unawaited(SessionDiagnosticService.instance.record('GOOGLE_DRIVE_AUTHORIZED'));
    await _preferences.setString(_savedAccountEmailKey, account.email);
    _restoreDiagnostic = 'SESSION_ACTIVE';

    return account.email;
  }

  Future<void> signOut() async {
    await initialize();
    await _google.signOut();
    await _preferences.remove(_savedAccountEmailKey);
    _setAccount(null);
    _restoreDiagnostic = 'SIGNED_OUT';
  }

  Future<String> switchAccount() async {
    await signOut();
    return connectAndTest();
  }
}
