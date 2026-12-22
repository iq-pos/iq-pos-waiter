import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pos_subterminal_app/main.dart';
import 'package:pos_subterminal_app/screens/app_update_screen.dart';
import 'package:pos_subterminal_app/services/app_update_service.dart';
import 'package:pos_subterminal_app/utils/semantic_version.dart';

class _FakePlatformAdapter implements AppUpdatePlatformAdapter {
  String version = '1.0.0';
  String buildNumber = '1';
  Directory tempDir;
  int? availableStorageBytes = 500 * 1024 * 1024;
  bool canInstall = true;
  bool grantOnRequest = true;
  AppInstallOutcome nextInstallOutcome = const AppInstallOutcome(success: true);

  int installCallCount = 0;
  int requestPermissionCallCount = 0;
  String? lastInstalledPath;

  _FakePlatformAdapter({required this.tempDir});

  @override
  Future<({String version, String buildNumber})> getPackageVersion() async =>
      (version: version, buildNumber: buildNumber);

  @override
  Future<Directory> getDownloadDirectory() async => tempDir;

  @override
  Future<int?> getAvailableStorageBytes(String directoryPath) async =>
      availableStorageBytes;

  @override
  Future<bool> canRequestPackageInstalls() async => canInstall;

  @override
  Future<bool> requestInstallPermission() async {
    requestPermissionCallCount++;
    if (grantOnRequest) {
      canInstall = true;
    }
    return canInstall;
  }

  @override
  Future<AppInstallOutcome> installApk(String filePath) async {
    installCallCount++;
    lastInstalledPath = filePath;
    if (!canInstall) {
      return AppInstallOutcome(
        success: false,
        errorKind: AppUpdateErrorKind.installPermissionDenied,
        message: 'Install permission not granted.',
        apkFilePath: filePath,
      );
    }
    return AppInstallOutcome(
      success: nextInstallOutcome.success,
      errorKind: nextInstallOutcome.errorKind,
      message: nextInstallOutcome.message,
      apkFilePath: filePath,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  late Directory tempDir;
  late _FakePlatformAdapter adapter;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppUpdateService.instance.resetForTests();
    tempDir = Directory.systemTemp.createTempSync('waiter_app_update_test_');
    adapter = _FakePlatformAdapter(tempDir: tempDir);
    AppUpdateService.instance.platformAdapter = adapter;
  });

  tearDown(() async {
    AppUpdateService.instance.resetForTests();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  group('SemanticVersion comparison', () {
    test('compares major.minor.patch numerically and handles prefixes', () {
      final v100 = SemanticVersion.tryParse('1.0.0')!;
      final v101 = SemanticVersion.tryParse('v1.0.1')!;
      final v120 = SemanticVersion.tryParse('1.2.0')!;
      final v1100 = SemanticVersion.tryParse('v1.10.0')!;

      expect(v100.isOlderThan(v101), isTrue);
      expect(v120.isOlderThan(v1100), isTrue);
      expect(v1100.isOlderThan(v120), isFalse);
      expect(v100.compareTo(SemanticVersion.tryParse('v1.0.0+1')!), equals(0));
    });

    test('handles prerelease precedence and rejects invalid tags', () {
      final stable = SemanticVersion.tryParse('1.0.0')!;
      final beta = SemanticVersion.tryParse('v1.0.0-beta.1')!;
      final beta2 = SemanticVersion.tryParse('v1.0.0-beta.2')!;

      expect(beta.isOlderThan(stable), isTrue);
      expect(stable.isOlderThan(beta), isFalse);
      expect(beta.isOlderThan(beta2), isTrue);

      expect(SemanticVersion.tryParse(''), isNull);
      expect(SemanticVersion.tryParse('latest'), isNull);
      expect(SemanticVersion.tryParse('1.2.3.4'), isNull);
    });
  });

  group('AppUpdateService', () {
    test('returns upToDate when installed == release, installed > release, or 404 (no releases yet)', () async {
      adapter.version = '1.0.1';
      AppUpdateService.instance.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'tag_name': 'v1.0.1',
            'assets': [
              {
                'id': 10,
                'name': 'iq-waiter-v1.0.1.apk',
                'size': 1024,
                'browser_download_url':
                    'https://github.com/iq-pos/iq-pos-waiter/releases/download/v1.0.1/iq-waiter-v1.0.1.apk',
              },
            ],
          }),
          200,
        ),
      );

      final same = await AppUpdateService.instance.checkForUpdate();
      expect(same.isUpToDate, isTrue);
      expect(same.hasUpdate, isFalse);

      adapter.version = '2.0.0';
      final newer = await AppUpdateService.instance.checkForUpdate();
      expect(newer.isUpToDate, isTrue);
      expect(newer.isInstalledNewer, isTrue);

      AppUpdateService.instance.httpClient = MockClient(
        (_) async => http.Response('{"message":"Not Found"}', 404),
      );
      final noReleaseYet = await AppUpdateService.instance.checkForUpdate();
      expect(noReleaseYet.isUpToDate, isTrue);
    });

    test('detects updateAvailable when GitHub release tag is newer and selects waiter APK', () async {
      adapter.version = '1.0.0';
      AppUpdateService.instance.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'tag_name': 'v1.0.2',
            'name': 'IQ Waiter v1.0.2',
            'body': 'Bug fixes and speed improvements',
            'assets': [
              {
                'id': 1,
                'name': 'other.apk',
                'size': 500,
                'browser_download_url': 'https://example.com/other.apk',
              },
              {
                'id': 2,
                'name': 'iq-waiter-v1.0.2.apk',
                'size': 2048,
                'browser_download_url': 'https://example.com/iq-waiter-v1.0.2.apk',
              },
            ],
          }),
          200,
        ),
      );

      final res = await AppUpdateService.instance.checkForUpdate();
      expect(res.hasUpdate, isTrue);
      expect(res.release?.version.formatted, '1.0.2');
      expect(res.release?.apkAsset.name, 'iq-waiter-v1.0.2.apk');
    });

    test('maps offline, invalid tag, and missing APK to structured errors', () async {
      AppUpdateService.instance.httpClient = MockClient(
        (_) async => throw const SocketException('Network unreachable'),
      );
      var res = await AppUpdateService.instance.checkForUpdate();
      expect(res.hasError, isTrue);
      expect(res.errorKind, AppUpdateErrorKind.noInternet);

      AppUpdateService.instance.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'tag_name': 'bad-tag',
            'assets': [
              {
                'id': 1,
                'name': 'iq-waiter.apk',
                'browser_download_url': 'https://example.com/iq-waiter.apk',
              },
            ],
          }),
          200,
        ),
      );
      res = await AppUpdateService.instance.checkForUpdate();
      expect(res.hasError, isTrue);
      expect(res.errorKind, AppUpdateErrorKind.invalidReleaseInfo);

      AppUpdateService.instance.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({'tag_name': 'v1.0.1', 'assets': []}),
          200,
        ),
      );
      res = await AppUpdateService.instance.checkForUpdate();
      expect(res.hasError, isTrue);
      expect(res.errorKind, AppUpdateErrorKind.noApkAsset);
    });

    test('downloads APK with progress and triggers installApk', () async {
      final apkBytes = Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 1, 2, 3, 4]);
      AppUpdateService.instance.downloaderOverride = ({
        required String url,
        required String savePath,
        required CancelToken cancelToken,
        required void Function(int received, int total) onProgress,
      }) async {
        onProgress(4, apkBytes.length);
        await File(savePath).writeAsBytes(apkBytes, flush: true);
        onProgress(apkBytes.length, apkBytes.length);
      };

      const release = AppReleaseInfo(
        tagName: 'v1.0.1',
        version: SemanticVersion(major: 1, minor: 0, patch: 1),
        releaseName: 'IQ Waiter v1.0.1',
        releaseNotes: '',
        apkAsset: AppReleaseAsset(
          id: 10,
          name: 'iq-waiter-v1.0.1.apk',
          sizeBytes: 8,
          browserDownloadUrl: 'https://example.com/iq-waiter-v1.0.1.apk',
        ),
      );

      final seenProgress = <int>[];
      final outcome = await AppUpdateService.instance.downloadAndInstallUpdate(
        release: release,
        onProgress: (p) => seenProgress.add(p.percentage),
      );

      expect(outcome.success, isTrue);
      expect(adapter.installCallCount, 1);
      expect(adapter.lastInstalledPath, endsWith('iq-waiter-v1.0.1.apk'));
      expect(File(adapter.lastInstalledPath!).existsSync(), isTrue);
      expect(seenProgress, contains(100));
    });

    test('blocks download when device storage is insufficient', () async {
      adapter.availableStorageBytes = 1024;
      const release = AppReleaseInfo(
        tagName: 'v1.0.1',
        version: SemanticVersion(major: 1, minor: 0, patch: 1),
        releaseName: 'IQ Waiter v1.0.1',
        releaseNotes: '',
        apkAsset: AppReleaseAsset(
          id: 10,
          name: 'iq-waiter-v1.0.1.apk',
          sizeBytes: 50 * 1024 * 1024,
          browserDownloadUrl: 'https://example.com/iq-waiter-v1.0.1.apk',
        ),
      );

      final outcome = await AppUpdateService.instance.downloadAndInstallUpdate(
        release: release,
        onProgress: (_) {},
      );

      expect(outcome.success, isFalse);
      expect(outcome.errorKind, AppUpdateErrorKind.insufficientStorage);
      expect(adapter.installCallCount, 0);
    });
  });

  group('AppUpdateScreen launch flow', () {
    testWidgets('shows Update and Skip when new version available; Skip enters app',
        (tester) async {
      adapter.version = '1.0.0';
      AppUpdateService.instance.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'tag_name': 'v1.0.5',
            'name': 'IQ Waiter v1.0.5',
            'body': 'New waiter features',
            'assets': [
              {
                'id': 42,
                'name': 'iq-waiter-v1.0.5.apk',
                'size': 1024 * 1024,
                'browser_download_url': 'https://example.com/iq-waiter-v1.0.5.apk',
              },
            ],
          }),
          200,
        ),
      );

      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? navigatedTo;
      await tester.pumpWidget(
        MaterialApp(
          home: AppUpdateScreen(
            resolveNextRoute: () async => '/login',
            onNavigateNext: (route) {
              navigatedTo = route;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('New Update Available!'), findsOneWidget);
      expect(find.text('v1.0.0'), findsOneWidget);
      expect(find.text('v1.0.5'), findsOneWidget);
      expect(find.byKey(const Key('update_now_btn')), findsOneWidget);
      expect(find.byKey(const Key('update_skip_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('update_skip_btn')));
      await tester.pumpAndSettle();

      expect(navigatedTo, '/login');
    });

    testWidgets('clicking Update downloads and launches APK install',
        (tester) async {
      adapter.version = '1.0.0';
      AppUpdateService.instance.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'tag_name': 'v1.0.5',
            'assets': [
              {
                'id': 42,
                'name': 'iq-waiter-v1.0.5.apk',
                'size': 10,
                'browser_download_url': 'https://example.com/iq-waiter-v1.0.5.apk',
              },
            ],
          }),
          200,
        ),
      );
      AppUpdateService.instance.downloaderOverride = ({
        required String url,
        required String savePath,
        required CancelToken cancelToken,
        required void Function(int received, int total) onProgress,
      }) async {
        File(savePath).writeAsBytesSync([0x50, 0x4B, 0x03, 0x04, 1], flush: true);
        onProgress(10, 10);
      };

      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: AppUpdateScreen(
            resolveNextRoute: () async => '/login',
            onNavigateNext: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('update_now_btn')));
      await tester.pumpAndSettle();

      expect(adapter.installCallCount, 1);
      expect(find.text('Install Update'), findsOneWidget);
    });

    testWidgets('auto-continues on launch when already up-to-date',
        (tester) async {
      adapter.version = '1.0.5';
      AppUpdateService.instance.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'tag_name': 'v1.0.5',
            'assets': [
              {
                'id': 42,
                'name': 'iq-waiter-v1.0.5.apk',
                'size': 10,
                'browser_download_url': 'https://example.com/iq-waiter-v1.0.5.apk',
              },
            ],
          }),
          200,
        ),
      );

      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? navigatedTo;
      await tester.pumpWidget(
        MaterialApp(
          home: AppUpdateScreen(
            autoContinueWhenUpToDate: true,
            resolveNextRoute: () async => '/home',
            onNavigateNext: (route) {
              navigatedTo = route;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(navigatedTo, '/home');
    });

    testWidgets('shows App Up-to-Date when autoContinueWhenUpToDate is false',
        (tester) async {
      adapter.version = '1.0.5';
      AppUpdateService.instance.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'tag_name': 'v1.0.5',
            'assets': [
              {
                'id': 42,
                'name': 'iq-waiter-v1.0.5.apk',
                'size': 10,
                'browser_download_url': 'https://example.com/iq-waiter-v1.0.5.apk',
              },
            ],
          }),
          200,
        ),
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: AppUpdateScreen(
            autoContinueWhenUpToDate: false,
            resolvedNextRoute: '/login',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('App Up-to-Date'), findsOneWidget);
      expect(find.byKey(const Key('update_continue_btn')), findsOneWidget);
    });

    testWidgets('MobilePosApp starts at /update-check when configured as initialRoute',
        (tester) async {
      adapter.version = '1.0.0';
      AppUpdateService.instance.httpClient = MockClient(
        (_) async => http.Response('{"message":"Not Found"}', 404),
      );

      await tester.pumpWidget(
        MobilePosApp(
          initialRoute: '/update-check',
          onResolveNextRoute: () async => '/login',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sign In'), findsOneWidget);
    });
  });
}
