import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class BackupCredentialService {
  BackupCredentialService._();

  static final BackupCredentialService instance =
      BackupCredentialService._();

  static const String _passwordKey = 'buw_cloud_backup_password_v1';

  // Default Android implementation uses Android Keystore to protect the
  // encryption key and AES-GCM to encrypt the stored value.
  final FlutterSecureStorage _storage = FlutterSecureStorage();

  Future<String?> readPassword() {
    return _storage.read(key: _passwordKey);
  }

  // Accept 8+ characters here to preserve access to older backups.
  // New passwords are enforced at 12+ characters by BackupCryptoService.
  Future<void> savePassword(String password) async {
    if (password.runes.length < 8) {
      throw ArgumentError('Password backup minimal 8 karakter.');
    }
    await _storage.write(key: _passwordKey, value: password);
  }

  Future<void> clearPassword() {
    return _storage.delete(key: _passwordKey);
  }
}
