import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class BackupCredentialService {
  BackupCredentialService._();

  static final BackupCredentialService instance =
      BackupCredentialService._();

  static const String _passwordKey = 'buw_cloud_backup_password_v1';
  static const String _rotationJournalKey = 'buw_cloud_backup_rotation_journal_v1';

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


  // Jurnal rotasi disimpan di secure storage karena memuat kedua
  // password yang diperlukan untuk pemulihan setelah aplikasi tertutup.
  Future<Map<String, dynamic>?> readRotationJournal() async {
    final raw = await _storage.read(key: _rotationJournalKey);

    if (raw == null || raw.isEmpty) return null;

    final decoded = jsonDecode(raw);

    if (decoded is! Map<String, dynamic> ||
        decoded['schema'] != 1 ||
        decoded['oldFileId'] is! String ||
        decoded['newFileId'] is! String ||
        decoded['oldPassword'] is! String ||
        decoded['newPassword'] is! String ||
        decoded['phase'] is! String) {
      throw const FormatException(
        'Jurnal rotasi backup tidak valid. Jurnal tidak dihapus.',
      );
    }

    final oldFileId = decoded['oldFileId'] as String;
    final newFileId = decoded['newFileId'] as String;
    final oldPassword = decoded['oldPassword'] as String;
    final newPassword = decoded['newPassword'] as String;
    final phase = decoded['phase'] as String;

    if (oldFileId.trim().isEmpty ||
        newFileId.trim().isEmpty ||
        oldFileId.trim() == newFileId.trim() ||
        oldPassword.isEmpty ||
        newPassword.isEmpty ||
        phase.trim().isEmpty) {
      throw const FormatException(
        'Data jurnal rotasi tidak lengkap atau tidak konsisten. '
        'Jurnal tidak dihapus.',
      );
    }

    return decoded;
  }

  Future<void> saveRotationJournal({
    required String oldFileId,
    required String newFileId,
    required String oldPassword,
    required String newPassword,
    required String phase,
  }) async {
    if (oldFileId.trim().isEmpty ||
        newFileId.trim().isEmpty ||
        oldFileId.trim() == newFileId.trim() ||
        oldPassword.isEmpty ||
        newPassword.isEmpty ||
        phase.trim().isEmpty) {
      throw ArgumentError('Data jurnal rotasi tidak lengkap.');
    }

    final journal = <String, dynamic>{
      'schema': 1,
      'oldFileId': oldFileId,
      'newFileId': newFileId,
      'oldPassword': oldPassword,
      'newPassword': newPassword,
      'phase': phase,
      'updatedAtUtc': DateTime.now().toUtc().toIso8601String(),
    };

    await _storage.write(
      key: _rotationJournalKey,
      value: jsonEncode(journal),
    );
  }

  Future<void> clearRotationJournal() {
    return _storage.delete(key: _rotationJournalKey);
  }
}
