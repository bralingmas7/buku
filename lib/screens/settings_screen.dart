import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../db.dart';
import '../services/backup_crypto_service.dart';
import '../services/backup_credential_service.dart';
import '../services/backup_status.dart';
import '../services/cloud_auto_backup_service.dart';
import '../services/google_drive_service.dart';
import '../services/shop_message_settings.dart';
import '../services/session_diagnostic_service.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _busy = false;
  bool _savingShop = false;
  final _shopNameController = TextEditingController();
  final _shopHeaderController = TextEditingController();
  final _shopFooterController = TextEditingController();

  String? _googleEmail;
  String _googleRestoreStatus = 'Belum diperiksa';
  StreamSubscription<GoogleSignInAccount?>? _googleAccountSubscription;
  bool _rotationRecoveryRunning = false;

  @override
  void initState() {
    super.initState();
    _loadShopSettings();

    final google = GoogleDriveService.instance;
    _googleEmail = google.account?.email;

    _googleAccountSubscription = google.accountChanges.listen(
      (account) {
        // Event tanpa akun tidak menghapus identitas yang tersimpan.
        // Logout eksplisit ditangani oleh _logoutGoogle().
        if (!mounted || account == null) return;

        setState(() {
          _googleEmail = account.email;
          _googleRestoreStatus =
              GoogleDriveService.instance.restoreDiagnostic;
        });
      },
      onError: (Object error, StackTrace stack) {
        debugPrint('Perubahan sesi Google gagal: $error');
      },
    );

    _restoreGoogleStatus();
  }

  Future<void> _exportSessionDiagnostic() async {
    try {
      final log = await SessionDiagnosticService.instance.readLog();

      if (log.trim().isEmpty) {
        _message('Belum ada log diagnostik.');
        return;
      }

      final now = DateTime.now();
      final stamp = '${now.year}'
          '${now.month.toString().padLeft(2, '0')}'
          '${now.day.toString().padLeft(2, '0')}_'
          '${now.hour.toString().padLeft(2, '0')}'
          '${now.minute.toString().padLeft(2, '0')}'
          '${now.second.toString().padLeft(2, '0')}';

      final result = await FilePicker.saveFile(
        dialogTitle: 'Ekspor log diagnostik sesi Google',
        fileName: 'google_session_diagnostic_$stamp.txt',
        bytes: Uint8List.fromList(utf8.encode(log)),
        mimeType: 'text/plain',
      );

      if (result != null) {
        _message('Log diagnostik berhasil diekspor.');
      }
    } catch (e) {
      _message('Ekspor log diagnostik gagal: $e');
    }
  }

  Future<void> _loadShopSettings() async {
    try {
      final settings = await ShopMessageSettings.load();
      if (!mounted) return;
      _shopNameController.text = settings.shopName;
      _shopHeaderController.text = settings.header;
      _shopFooterController.text = settings.footer;
    } catch (e) {
      debugPrint('Gagal memuat pengaturan warung: $e');
    }
  }

  Future<void> _saveShopSettings() async {
    if (_savingShop) return;
    setState(() => _savingShop = true);
    try {
      await ShopMessageSettings(
        shopName: _shopNameController.text,
        header: _shopHeaderController.text,
        footer: _shopFooterController.text,
      ).save();

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Pengaturan warung berhasil disimpan.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Gagal menyimpan pengaturan: $e')),
      );
    } finally {
      if (mounted) setState(() => _savingShop = false);
    }
  }

  @override
  void dispose() {
    _googleAccountSubscription?.cancel();
    _shopNameController.dispose();
    _shopHeaderController.dispose();
    _shopFooterController.dispose();
    super.dispose();
  }

  Future<void> _restoreGoogleStatus() async {
    try {
      final google = GoogleDriveService.instance;
      final account = await google.restoreAccount();
      final savedEmail = await google.loadSavedAccountEmail();

      if (!mounted) return;

      setState(() {
        _googleEmail = account?.email ?? savedEmail;
        final base = account != null
            ? 'SESI_AKTIF'
            : savedEmail != null
                ? 'IDENTITAS_TERSIMPAN_SESI_BELUM_AKTIF'
                : 'BELUM_TERHUBUNG';
        _googleRestoreStatus = '$base | ${google.restoreDiagnostic}';
      });
      if (account != null) {
        await _recoverPendingCloudPasswordRotation();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _googleRestoreStatus =
            GoogleDriveService.instance.restoreDiagnostic;
      });
      debugPrint('Pemulihan status Google gagal: $e');
    }
  }

  Future<void> _connectGoogle() async {
    if (_busy) return;
    setState(() => _busy = true);

    try {
      final email =
          await GoogleDriveService.instance.connectAndTest();

      if (!mounted) return;
      setState(() => _googleEmail = email);
      _message('Google Drive berhasil terhubung: $email');
      await _recoverPendingCloudPasswordRotation();
    } catch (e) {
      _message('Koneksi Google gagal: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _switchGoogle() async {
    if (_busy) return;
    setState(() => _busy = true);

    try {
      final email =
          await GoogleDriveService.instance.switchAccount();

      if (!mounted) return;
      setState(() => _googleEmail = email);
      _message('Akun Google berhasil diganti: $email');
      await _recoverPendingCloudPasswordRotation();
    } catch (e) {
      _message('Ganti akun gagal: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _logoutGoogle() async {
    if (_busy) return;
    setState(() => _busy = true);

    try {
      await GoogleDriveService.instance.signOut();

      if (!mounted) return;
      setState(() => _googleEmail = null);
      _message('Logout Google berhasil. Data lokal tetap aman.');
    } catch (e) {
      _message('Logout Google gagal: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _backup() async {
    if (_busy) return;
    setState(() => _busy = true);

    try {
      final revision = BackupStatus.instance.revision;
      final data = await AppDb.instance.exportBackup();
      final json = const JsonEncoder.withIndent('  ').convert(data);
      final now = DateTime.now();
      final stamp = '${now.year}'
          '${now.month.toString().padLeft(2, '0')}'
          '${now.day.toString().padLeft(2, '0')}_'
          '${now.hour.toString().padLeft(2, '0')}'
          '${now.minute.toString().padLeft(2, '0')}';

      final result = await FilePicker.saveFile(
        dialogTitle: 'Simpan backup Buku Utang Warung',
        fileName: 'backup_buku_utang_$stamp.json',
        bytes: Uint8List.fromList(utf8.encode(json)),
        mimeType: 'application/json',
      );

      if (result != null) {
        await BackupStatus.instance.markLocalBackedUp(revision);
        _message('File backup berhasil disimpan.');
      }
    } catch (e) {
      _message('Backup gagal: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    if (_busy) return;
    setState(() => _busy = true);

    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );

      if (file == null) return;

      final bytes = await file.readAsBytes();
      final decoded = jsonDecode(utf8.decode(bytes));

      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Isi file JSON tidak valid');
      }

      // Periksa semua isi file sebelum meminta persetujuan penggantian data.
      AppDb.validateBackupData(decoded);

      final customerCount = (decoded['customers'] as List).length;
      final txnCount = (decoded['transactions'] as List).length;

      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Pulihkan data?'),
          content: Text(
            'Data saat ini akan DIGANTI dengan isi backup.\n\n'
            'Pelanggan: $customerCount\n'
            'Transaksi: $txnCount\n\n'
            'Pastikan Anda sudah membuat backup data saat ini.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Ganti dan pulihkan'),
            ),
          ],
        ),
      );

      if (confirmed != true || !mounted) return;

      await AppDb.instance.restoreBackup(decoded);
      _message('Restore berhasil. Data telah dipulihkan.');
    } catch (e) {
      _message('Restore gagal. Data lama tetap aman: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }


  Future<String?> _askCloudPassword({required bool confirm}) async {
    final passwordController = TextEditingController();
    final confirmController = TextEditingController();
    final formKey = GlobalKey<FormState>();
    String? mismatch;

    try {
      return await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: Text(
              confirm ? 'Buat password backup' : 'Password backup',
            ),
            content: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: passwordController,
                    obscureText: true,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: 'Password backup',
                      helperText: confirm
                          ? 'Minimal 12 karakter untuk password baru'
                          : 'Minimal 8 karakter untuk kompatibilitas backup lama',
                    ),
                    validator: (value) {
                      final minimumLength = confirm
                          ? BackupCryptoService.minimumPasswordLength
                          : 8;
                      if ((value ?? '').runes.length < minimumLength) {
                        return 'Password minimal $minimumLength karakter.';
                      }
                      return null;
                    },
                  ),
                  if (confirm) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: confirmController,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Ulangi password backup',
                      ),
                      onChanged: (_) {
                        if (mismatch != null) {
                          setDialogState(() => mismatch = null);
                        }
                      },
                    ),
                  ],
                  if (mismatch != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      mismatch!,
                      style: TextStyle(
                        color: Theme.of(dialogContext).colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  const Text(
                    'Password ini berbeda dari password Google. '
                    'Setelah berhasil diverifikasi, password disimpan aman '
                    'di perangkat ini. Password tidak dikirim ke Google Drive. '
                    'Jika lupa, backup tidak dapat dipulihkan.',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Batal'),
              ),
              FilledButton(
                onPressed: () {
                  if (formKey.currentState?.validate() != true) return;

                  if (confirm &&
                      passwordController.text != confirmController.text) {
                    setDialogState(
                      () => mismatch = 'Password yang dimasukkan tidak sama.',
                    );
                    return;
                  }

                  Navigator.pop(dialogContext, passwordController.text);
                },
                child: const Text('Lanjutkan'),
              ),
            ],
          ),
        ),
      );
    } finally {
      passwordController.dispose();
      confirmController.dispose();
    }
  }

  Future<void> _cloudBackup() async {
    if (_busy || _googleEmail == null) return;

    setState(() => _busy = true);

    try {
      if (await _blockIfCloudRotationPending()) return;
      if (GoogleDriveService.instance.account == null) {
        final email = await GoogleDriveService.instance.connectAndTest();
        if (!mounted) return;
        setState(() => _googleEmail = email);
      }

      var password = await BackupCredentialService.instance.readPassword();
      var savePasswordAfterUpload = false;

      if (password != null &&
          password.runes.length < BackupCryptoService.minimumPasswordLength) {
        _message(
          'Password lama perlu diperbarui melalui Ganti Password Backup.',
        );
        return;
      }

      if (password == null) {
        final existing =
            await GoogleDriveService.instance.listEncryptedBackups();

        if (existing.isNotEmpty) {
          _message(
            'Backup cloud sudah ada, tetapi password belum tersimpan. '
            'Gunakan Pulihkan atau Ganti Password Backup terlebih dahulu.',
          );
          return;
        }

        password = await _askCloudPassword(confirm: true);
        if (password == null || !mounted) return;
        savePasswordAfterUpload = true;
      }

      final revision = BackupStatus.instance.revision;
      final data = await AppDb.instance.exportBackup();
      final encrypted =
          await BackupCryptoService.instance.encryptBackup(data, password);

      final uploaded =
          await GoogleDriveService.instance.uploadEncryptedBackup(encrypted);

      if (savePasswordAfterUpload) {
        try {
          await BackupCredentialService.instance.savePassword(password);
        } catch (e) {
          _message(
            'Backup berhasil diunggah (${uploaded.name}), tetapi password '
            'belum tersimpan di HP. Simpan password yang tadi dimasukkan '
            'dengan aman. Detail: $e',
          );
          return;
        }
      }

      await BackupStatus.instance.markBackedUp(revision);
      _message('Backup terenkripsi berhasil diunggah: ${uploaded.name}');
    } catch (e) {
      _message('Backup Google Drive gagal: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }


  Future<bool> _blockIfCloudRotationPending() async {
    try {
      final journal =
          await BackupCredentialService.instance.readRotationJournal();
      if (journal == null) return false;

      _message(
        'Masih ada proses pergantian password backup yang belum selesai. '
        'Hubungkan akun Google yang sama seperti saat proses rotasi, '
        'lalu buka kembali Pengaturan untuk pemulihan otomatis.',
      );
      return true;
    } catch (e) {
      _message(
        'Jurnal rotasi tidak dapat dibaca. Demi keamanan, operasi backup '
        'dan restore dihentikan. Detail: $e',
      );
      return true;
    }
  }

  Future<void> _recoverPendingCloudPasswordRotation() async {
    if (_rotationRecoveryRunning) return;
    _rotationRecoveryRunning = true;

    try {
      final credentials = BackupCredentialService.instance;
      final journal = await credentials.readRotationJournal();
      if (journal == null) return;

      if (GoogleDriveService.instance.account == null) {
        _message(
          'Ada rotasi password yang tertunda. Hubungkan akun Google '
          'yang sama seperti saat rotasi dilakukan.',
        );
        return;
      }

      final oldFileId = journal['oldFileId'] as String;
      final newFileId = journal['newFileId'] as String;
      final oldPassword = journal['oldPassword'] as String;
      final newPassword = journal['newPassword'] as String;

      final drive = GoogleDriveService.instance;
      final oldMeta = await drive.getEncryptedBackupMetadata(oldFileId);
      final newMeta = await drive.getEncryptedBackupMetadata(newFileId);

      final oldProps = oldMeta.appProperties ?? <String, String>{};
      final newProps = newMeta.appProperties ?? <String, String>{};

      final oldCanonical = oldMeta.trashed != true &&
          oldProps['app'] == 'buku_utang_warung' &&
          oldProps['format'] == 'encrypted_backup';
      final newCanonical = newMeta.trashed != true &&
          newProps['app'] == 'buku_utang_warung' &&
          newProps['format'] == 'encrypted_backup';
      final newStaging = newMeta.trashed != true &&
          newProps['app'] == 'buku_utang_warung_staging' &&
          newProps['format'] == 'encrypted_backup_staging';

      if (newCanonical) {
        final encrypted = await drive.downloadEncryptedBackup(newFileId);
        final decoded = await BackupCryptoService.instance.decryptBackup(
          encrypted,
          newPassword,
        );
        AppDb.validateBackupData(decoded);

        if (!oldCanonical && oldMeta.trashed != true) {
          throw StateError(
            'Status backup lama tidak sesuai. Kedua file dan jurnal dipertahankan.',
          );
        }

        // Bandingkan isi backup lama dan baru sebelum menyimpan password
        // atau membuang backup lama yang masih aktif.
        if (oldCanonical) {
          final oldEncrypted =
              await drive.downloadEncryptedBackup(oldFileId);
          final oldDecoded =
              await BackupCryptoService.instance.decryptBackup(
            oldEncrypted,
            oldPassword,
          );
          AppDb.validateBackupData(oldDecoded);

          if (jsonEncode(oldDecoded) != jsonEncode(decoded)) {
            throw StateError(
              'Isi backup baru berbeda dari backup lama. '
              'Kedua file dan jurnal dipertahankan untuk pemeriksaan.',
            );
          }
        }

        await credentials.savePassword(newPassword);

        if (oldCanonical) {
          await drive.trashEncryptedBackup(oldFileId);
          final checkedOld = await drive.getEncryptedBackupMetadata(oldFileId);
          if (checkedOld.trashed != true) {
            throw StateError(
              'Backup baru aktif, tetapi backup lama belum terkonfirmasi masuk sampah.',
            );
          }
        }

        await credentials.saveRotationJournal(
          oldFileId: oldFileId,
          newFileId: newFileId,
          oldPassword: oldPassword,
          newPassword: newPassword,
          phase: 'oldTrashed',
        );
        await credentials.clearRotationJournal();

        // Lanjutkan backup jika masih ada perubahan tertunda.
        CloudAutoBackupService.instance.requestBackup();

        _message(
          'Pemulihan rotasi selesai: backup baru terverifikasi dan password baru tersimpan.',
        );
        return;
      }

      if (oldCanonical && (newStaging || newMeta.trashed == true)) {
        final encrypted = await drive.downloadEncryptedBackup(oldFileId);
        final decoded = await BackupCryptoService.instance.decryptBackup(
          encrypted,
          oldPassword,
        );
        AppDb.validateBackupData(decoded);

        await credentials.savePassword(oldPassword);

        if (newStaging) {
          await drive.trashEncryptedBackup(newFileId);
          final checkedNew = await drive.getEncryptedBackupMetadata(newFileId);
          if (checkedNew.trashed != true) {
            throw StateError(
              'File staging belum terkonfirmasi masuk sampah. Jurnal dipertahankan.',
            );
          }
        }

        await credentials.clearRotationJournal();

        // Lanjutkan backup jika masih ada perubahan tertunda.
        CloudAutoBackupService.instance.requestBackup();
        _message(
          'Rotasi dibatalkan dengan aman. Backup lama tetap aktif dan password lama dipulihkan.',
        );
        return;
      }

      throw StateError(
        'Status kedua file Drive tidak cocok dengan skenario aman. '
        'Tidak ada file yang dihapus dan jurnal tetap disimpan.',
      );
    } catch (e) {
      _message(
        'Pemulihan rotasi belum dapat diselesaikan. Jangan hapus atau '
        'mengubah file Drive maupun password. Jurnal tetap dipertahankan. '
        'Detail: $e',
      );
    } finally {
      _rotationRecoveryRunning = false;
    }
  }

  Future<void> _rotateCloudPassword() async {
    if (_busy || _googleEmail == null) return;

    setState(() => _busy = true);

    String? stagedFileId;
    bool journalCreated = false;

    try {
      if (await _blockIfCloudRotationPending()) return;
      if (GoogleDriveService.instance.account == null) {
        final email =
            await GoogleDriveService.instance.connectAndTest();
        if (!mounted) return;
        setState(() => _googleEmail = email);
      }

      final files =
          await GoogleDriveService.instance.listEncryptedBackups();
      if (files.isEmpty) {
        _message('Belum ada backup cloud yang bisa diganti kuncinya.');
        return;
      }

      final oldFileId = files.first.id;
      if (oldFileId == null || oldFileId.isEmpty) {
        throw StateError('ID backup lama tidak tersedia.');
      }

      final oldMeta = await GoogleDriveService.instance
          .getEncryptedBackupMetadata(oldFileId);
      final oldProps = oldMeta.appProperties ?? <String, String>{};
      if (oldMeta.trashed == true ||
          oldProps['app'] != 'buku_utang_warung' ||
          oldProps['format'] != 'encrypted_backup') {
        throw StateError('Backup lama bukan file kanonis yang aktif.');
      }

      final oldEncrypted =
          await GoogleDriveService.instance.downloadEncryptedBackup(oldFileId);

      var oldPassword =
          await BackupCredentialService.instance.readPassword();
      Map<String, dynamic>? originalData;

      if (oldPassword != null) {
        try {
          originalData = await BackupCryptoService.instance.decryptBackup(
            oldEncrypted,
            oldPassword,
          );
          AppDb.validateBackupData(originalData);
        } catch (_) {
          originalData = null;
        }
      }

      if (originalData == null) {
        oldPassword = await _askCloudPassword(confirm: false);
        if (oldPassword == null || !mounted) return;
        originalData = await BackupCryptoService.instance.decryptBackup(
          oldEncrypted,
          oldPassword,
        );
        AppDb.validateBackupData(originalData);
      }

      final verifiedOldPassword = oldPassword;
      if (verifiedOldPassword == null) {
        throw StateError('Password backup lama tidak tersedia.');
      }

      final newPassword = await _askCloudPassword(confirm: true);
      if (newPassword == null || !mounted) return;

      final newEncrypted =
          await BackupCryptoService.instance.encryptBackup(
        originalData,
        newPassword,
      );

      final uploaded = await GoogleDriveService.instance
          .createEncryptedBackupVersion(newEncrypted);
      stagedFileId = uploaded.id;
      if (stagedFileId == null || stagedFileId!.isEmpty) {
        throw StateError('ID backup staging tidak tersedia.');
      }

      await BackupCredentialService.instance.saveRotationJournal(
        oldFileId: oldFileId,
        newFileId: stagedFileId!,
        oldPassword: verifiedOldPassword,
        newPassword: newPassword,
        phase: 'stagingCreated',
      );
      journalCreated = true;

      final downloadedNew = await GoogleDriveService.instance
          .downloadEncryptedBackup(stagedFileId!);
      final verifiedData =
          await BackupCryptoService.instance.decryptBackup(
        downloadedNew,
        newPassword,
      );
      AppDb.validateBackupData(verifiedData);

      if (jsonEncode(verifiedData) != jsonEncode(originalData)) {
        throw StateError('Isi backup baru tidak sama dengan backup lama.');
      }

      await BackupCredentialService.instance.saveRotationJournal(
        oldFileId: oldFileId,
        newFileId: stagedFileId!,
        oldPassword: verifiedOldPassword,
        newPassword: newPassword,
        phase: 'stagingVerified',
      );

      await BackupCredentialService.instance.savePassword(newPassword);
      await BackupCredentialService.instance.saveRotationJournal(
        oldFileId: oldFileId,
        newFileId: stagedFileId!,
        oldPassword: verifiedOldPassword,
        newPassword: newPassword,
        phase: 'newPasswordSaved',
      );

      await GoogleDriveService.instance
          .activateEncryptedBackupVersion(stagedFileId!);

      final activated = await GoogleDriveService.instance
          .getEncryptedBackupMetadata(stagedFileId!);
      final activatedProps =
          activated.appProperties ?? <String, String>{};
      if (activated.trashed == true ||
          activatedProps['app'] != 'buku_utang_warung' ||
          activatedProps['format'] != 'encrypted_backup') {
        throw StateError(
          'Aktivasi belum terkonfirmasi. Jurnal rotasi dipertahankan.',
        );
      }

      await BackupCredentialService.instance.saveRotationJournal(
        oldFileId: oldFileId,
        newFileId: stagedFileId!,
        oldPassword: verifiedOldPassword,
        newPassword: newPassword,
        phase: 'newActivated',
      );

      await GoogleDriveService.instance.trashEncryptedBackup(oldFileId);
      final oldAfterTrash = await GoogleDriveService.instance
          .getEncryptedBackupMetadata(oldFileId);
      if (oldAfterTrash.trashed != true) {
        throw StateError(
          'Backup baru aktif, tetapi backup lama belum terkonfirmasi masuk sampah.',
        );
      }

      await BackupCredentialService.instance.saveRotationJournal(
        oldFileId: oldFileId,
        newFileId: stagedFileId!,
        oldPassword: verifiedOldPassword,
        newPassword: newPassword,
        phase: 'oldTrashed',
      );
      await BackupCredentialService.instance.clearRotationJournal();

      // Lanjutkan backup jika masih ada perubahan tertunda.
      CloudAutoBackupService.instance.requestBackup();

      _message('Password backup berhasil diganti dan diverifikasi.');
    } catch (e) {
      if (journalCreated) {
        _message(
          'Proses rotasi belum selesai. Kedua file dan jurnal dipertahankan '
          'agar dapat dipulihkan saat akun Google yang sama terhubung kembali. '
          'Jangan hapus file Drive atau mengubah password. Detail: $e',
        );
      } else {
        _message(
          'Ganti password backup gagal. Backup lama tetap dipertahankan. '
          'Jika file staging sempat dibuat, file itu dibiarkan untuk pemeriksaan. '
          'Detail: $e',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearSavedCloudPassword() async {
    if (_busy) return;

    setState(() => _busy = true);

    try {
      if (await _blockIfCloudRotationPending()) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Hapus password dari HP?'),
          content: const Text(
            'Tindakan ini hanya menghapus password tersimpan di perangkat. '
            'Backup Google Drive tidak berubah dan tetap memakai password lama. '
            'Saat restore berikutnya, password lama harus dimasukkan kembali.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Hapus dari HP'),
            ),
          ],
        ),
      );

      if (confirmed != true || !mounted) return;

      await BackupCredentialService.instance.clearPassword();
      _message('Password tersimpan di HP berhasil dihapus.');
    } catch (e) {
      _message('Gagal menghapus password dari HP: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cloudRestore() async {
    if (_busy || _googleEmail == null) return;

    setState(() => _busy = true);

    try {
      if (await _blockIfCloudRotationPending()) return;
      if (GoogleDriveService.instance.account == null) {
        final email = await GoogleDriveService.instance.connectAndTest();
        if (!mounted) return;
        setState(() => _googleEmail = email);
      }

      final files =
          await GoogleDriveService.instance.listEncryptedBackups();

      if (!mounted) return;

      if (files.isEmpty) {
        _message('Belum ada backup Buku Utang Warung di Google Drive.');
        return;
      }

      // Drive service returns only the newest canonical backup.
      final selectedFile = files.first;
      final fileId = selectedFile.id;
      if (fileId == null || fileId.isEmpty) {
        throw StateError('ID backup Google Drive tidak tersedia.');
      }

      var password = await BackupCredentialService.instance.readPassword();
      final needsSecureSave = password == null;

      if (password == null) {
        password = await _askCloudPassword(confirm: false);
      }
      if (password == null || !mounted) return;

      final encrypted =
          await GoogleDriveService.instance.downloadEncryptedBackup(fileId);

      final decoded =
          await BackupCryptoService.instance.decryptBackup(
        encrypted,
        password,
      );

      // Validasi struktur backup sebelum menyimpan password.
      AppDb.validateBackupData(decoded);

      if (needsSecureSave) {
        await BackupCredentialService.instance.savePassword(password);
      }

      final customerCount = (decoded['customers'] as List).length;
      final transactionCount = (decoded['transactions'] as List).length;

      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Pulihkan backup cloud?'),
          content: Text(
            'Data lokal saat ini akan DIGANTI dengan isi backup cloud.\n\n'
            'Pelanggan: $customerCount\n'
            'Transaksi: $transactionCount\n\n'
            'Pastikan Anda sudah memiliki salinan data saat ini.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Ganti dan pulihkan'),
            ),
          ],
        ),
      );

      if (confirmed != true || !mounted) return;

      await AppDb.instance.restoreBackup(decoded);
      _message('Restore dari Google Drive berhasil.');
    } catch (e) {
      _message('Restore Google Drive gagal. Data lokal tidak diganti: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Pengaturan')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.storefront_outlined),
                    title: Text('Identitas warung'),
                    subtitle: Text(
                      'Nama dan format pesan untuk penagihan serta bukti pelunasan.',
                    ),
                  ),
                  TextField(
                    controller: _shopNameController,
                    decoration: const InputDecoration(
                      labelText: 'Nama warung',
                      hintText: 'Contoh: Warung Berkah',
                    ),
                    textCapitalization: TextCapitalization.words,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _shopHeaderController,
                    decoration: const InputDecoration(
                      labelText: 'Header / pembuka pesan',
                      hintText: 'Teks pembuka (opsional)',
                    ),
                    minLines: 1,
                    maxLines: 3,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _shopFooterController,
                    decoration: const InputDecoration(
                      labelText: 'Footer / penutup pesan',
                      hintText: 'Teks penutup (opsional)',
                    ),
                    minLines: 1,
                    maxLines: 3,
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _savingShop ? null : _saveShopSettings,
                      icon: const Icon(Icons.save_outlined),
                      label: Text(
                        _savingShop ? 'Menyimpan...' : 'Simpan pengaturan warung',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.backup_outlined),
                  title: Text('Backup lokal'),
                  subtitle: Text(
                    'Simpan semua pelanggan dan transaksi ke file JSON.',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _backup,
                      icon: const Icon(Icons.save_alt),
                      label: const Text('Buat backup'),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.restore),
                  title: Text('Pulihkan backup'),
                  subtitle: Text(
                    'Pilih file JSON. Data saat ini akan diganti setelah konfirmasi.',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _restore,
                      icon: const Icon(Icons.folder_open),
                      label: const Text('Pilih file backup'),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.cloud_outlined),
                    title: Text('Google Drive'),
                    subtitle: Text(
                      'Backup terenkripsi otomatis setelah data berubah, selama akun Google login dan internet tersedia.',
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            GoogleDriveService.instance.account != null
                                ? 'Sesi Google aktif.'
                                : _googleEmail != null
                                    ? 'Akun tersimpan. Ketuk "Verifikasi akun Google" '
                                        'sebelum backup atau pulihkan.'
                                    : 'Belum terhubung ke Google Drive.',
                            style: const TextStyle(fontSize: 13),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Detail teknis: $_googleRestoreStatus',
                            style: const TextStyle(fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_googleEmail != null) ...[
                    const SizedBox(height: 8),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.account_circle_outlined),
                      title: const Text('Akun Google terakhir digunakan'),
                      subtitle: Text(_googleEmail!),
                    ),
                    if (GoogleDriveService.instance.account == null) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _busy ? null : _connectGoogle,
                          icon: const Icon(Icons.login),
                          label: const Text('Verifikasi akun Google'),
                        ),
                      ),
                    ],
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _switchGoogle,
                        icon: const Icon(Icons.switch_account),
                        label: const Text('Ganti akun Google'),
                      ),
                    ),
                    SizedBox(
                      width: double.infinity,
                      child: TextButton.icon(
                        onPressed: _busy ? null : _logoutGoogle,
                        icon: const Icon(Icons.logout),
                        label: const Text('Logout Google'),
                      ),
                    ),
                  ] else
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _busy ? null : _connectGoogle,
                        icon: const Icon(Icons.login),
                        label: const Text('Hubungkan Google Drive'),
                      ),
                    ),
                  if (_googleEmail != null) ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _busy ? null : _cloudBackup,
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: const Text('Backup ke Google Drive'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _cloudRestore,
                        icon: const Icon(Icons.cloud_download_outlined),
                        label: const Text('Pulihkan dari Google Drive'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _rotateCloudPassword,
                        icon: const Icon(Icons.password),
                        label: const Text('Ganti Password Backup'),
                      ),
                    ),
                    const SizedBox(height: 4),
                    SizedBox(
                      width: double.infinity,
                      child: TextButton.icon(
                        onPressed: _busy ? null : _clearSavedCloudPassword,
                        icon: const Icon(Icons.key_off),
                        label: const Text('Hapus Password Tersimpan dari HP'),
                      ),
                    ),
                  ],
                  const Divider(height: 24),
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.bug_report_outlined),
                    title: Text('Diagnostik sesi Google'),
                    subtitle: Text(
                      'Pencatatan otomatis setiap aplikasi dibuka. '
                      'Merekam tahapan pemulihan sesi dan lifecycle aplikasi.',
                    ),
                  ),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _exportSessionDiagnostic,
                      icon: const Icon(Icons.text_snippet_outlined),
                      label: const Text('Ekspor log diagnostik (TXT)'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Log tidak menyimpan token, password, email, atau isi database. '
                    'Jika aplikasi dihentikan paksa, catatan akhir mungkin tidak sempat dibuat.',
                    style: TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Backup cloud dienkripsi AES-256-GCM sebelum dikirim. '
                    'Password baru minimal 12 karakter dan disimpan aman di '
                    'perangkat ini. Perangkat baru tetap memerlukan password '
                    'untuk restore.',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          if (_busy) ...[
            const SizedBox(height: 20),
            const Center(child: CircularProgressIndicator()),
          ],
          const SizedBox(height: 16),
          const Text(
            'Data aplikasi tetap tersimpan di perangkat. '
            'Logout akun Google nantinya tidak akan menghapus data lokal.',
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}
