import 'dart:async';

import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'services/google_drive_service.dart';
import 'services/cloud_auto_backup_service.dart';
import 'services/session_diagnostic_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SessionDiagnosticService.instance.start();
  runApp(const BukuUtangApp());

  CloudAutoBackupService.instance.start();

  // Restore Google session without delaying offline-first app startup.
  unawaited(
    GoogleDriveService.instance.restoreAccount().then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        debugPrint('Pemulihan sesi Google saat startup gagal: $error');
      },
    ),
  );
}

class BukuUtangApp extends StatelessWidget {
  const BukuUtangApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Buku Utang Warung',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2E7D32)),
        visualDensity: VisualDensity.standard,
      ),
      home: const HomeScreen(),
    );
  }
}
