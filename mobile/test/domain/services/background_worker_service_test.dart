import 'dart:async';

import 'package:background_downloader/background_downloader.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/data/data_controller.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/domain/services/hash.service.dart';
import 'package:immich_mobile/domain/services/local_sync.service.dart';
import 'package:immich_mobile/domain/services/phone_embedding.service.dart';
import 'package:immich_mobile/domain/services/sync_stream.service.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/platform/embedder_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/sync.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/background_upload.service.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../fixtures/user.stub.dart';
import '../../service.mocks.dart';

class MockDataController extends Mock implements DataController {}

class MockLocalSyncService extends Mock implements LocalSyncService {}

class MockSyncStreamService extends Mock implements SyncStreamService {}

class MockHashService extends Mock implements HashService {}

class MockPhoneEmbeddingService extends Mock implements PhoneEmbeddingService {}

class MockEmbedderApi extends Mock implements EmbedderApi {}

void main() {
  late BackgroundWorkerBgService sut;
  late MockLocalSyncService mockLocalSyncService;
  late MockSyncStreamService mockRemoteSyncService;
  late MockBackgroundUploadService mockBackgroundUploadService;
  late MockForegroundUploadService mockForegroundUploadService;
  late MockPhoneEmbeddingService mockPhoneEmbeddingService;
  late MockEmbedderApi mockEmbedderApi;
  late List<Override> overrides;
  late Drift db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    registerFallbackValue(Completer<void>());
    registerFallbackValue(const UploadCallbacks());
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await SettingsRepository.ensureInitialized(db);
    await SettingsRepository.instance.write(SettingsKey.backupEnabled, true);
  });

  tearDownAll(() async {
    debugDefaultTargetPlatformOverride = null;
    await db.close();
  });

  setUp(() {
    mockLocalSyncService = MockLocalSyncService();
    final mockHashService = MockHashService();
    final mockUserService = MockUserService();
    mockRemoteSyncService = MockSyncStreamService();
    mockBackgroundUploadService = MockBackgroundUploadService();
    mockForegroundUploadService = MockForegroundUploadService();
    mockPhoneEmbeddingService = MockPhoneEmbeddingService();
    mockEmbedderApi = MockEmbedderApi();

    when(() => mockLocalSyncService.sync()).thenAnswer((_) async {});
    when(() => mockHashService.hashAssets()).thenAnswer((_) async {});
    when(() => mockUserService.tryGetMyUser()).thenReturn(UserStub.admin);
    when(() => mockUserService.watchMyUser()).thenAnswer((_) => const Stream.empty());
    when(() => mockBackgroundUploadService.getActiveTasks(kBackupGroup)).thenAnswer((_) async => []);
    when(() => mockBackgroundUploadService.uploadBackupCandidates(any())).thenAnswer((_) async {});
    when(() => mockBackgroundUploadService.resume()).thenAnswer((_) async {});
    when(() => mockPhoneEmbeddingService.embedPhoneOnlyItems()).thenAnswer((_) async => false);
    when(() => mockEmbedderApi.embedOlderItemsWhenPluggedIn()).thenAnswer((_) async {});

    overrides = [
      localSyncServiceProvider.overrideWithValue(mockLocalSyncService),
      syncStreamServiceProvider.overrideWithValue(mockRemoteSyncService),
      hashServiceProvider.overrideWithValue(mockHashService),
      currentUserProvider.overrideWith((ref) => CurrentUserProvider(mockUserService)),
      foregroundUploadServiceProvider.overrideWithValue(mockForegroundUploadService),
      phoneEmbeddingServiceProvider.overrideWithValue(mockPhoneEmbeddingService),
      embedderApiProvider.overrideWithValue(mockEmbedderApi),
      backgroundUploadServiceProvider.overrideWithValue(mockBackgroundUploadService),
    ];
    sut = BackgroundWorkerBgService(
      dataController: MockDataController(),
      apiService: MockApiService(),
      overrides: overrides,
    );
  });

  group('onIosUpload', () {
    test('lists a new batch only after the remote sync finished', () async {
      final remoteSync = Completer<bool>();
      when(() => mockRemoteSyncService.sync()).thenAnswer((_) => remoteSync.future);

      final upload = sut.onIosUpload(true, 20);
      await pumpEventQueue();
      verifyNever(() => mockBackgroundUploadService.uploadBackupCandidates(any()));

      remoteSync.complete(true);
      await upload;
      verify(() => mockBackgroundUploadService.uploadBackupCandidates(UserStub.admin.id)).called(1);
    });

    test('does not list a new batch when the remote sync fails', () async {
      when(() => mockRemoteSyncService.sync()).thenAnswer((_) async => false);

      await sut.onIosUpload(true, 20);

      verifyNever(() => mockBackgroundUploadService.uploadBackupCandidates(any()));
    });

    test('does not list a new batch when the run times out before the remote sync finished', () {
      fakeAsync((async) {
        final remoteSync = Completer<bool>();
        when(() => mockRemoteSyncService.sync()).thenAnswer((_) => remoteSync.future);

        unawaited(sut.onIosUpload(true, 20));
        async.elapse(const Duration(seconds: 20));
        // a cancelled sync can still return true
        remoteSync.complete(true);
        async.flushMicrotasks();

        verifyNever(() => mockBackgroundUploadService.uploadBackupCandidates(any()));
      });
    });

    test('resumes pending uploads without waiting for the remote sync', () async {
      final remoteSync = Completer<bool>();
      when(() => mockRemoteSyncService.sync()).thenAnswer((_) => remoteSync.future);
      when(
        () => mockBackgroundUploadService.getActiveTasks(kBackupGroup),
      ).thenAnswer((_) async => [UploadTask(url: 'https://example.com', filename: 'photo.jpg')]);

      final upload = sut.onIosUpload(true, 20);
      await pumpEventQueue();
      verify(() => mockBackgroundUploadService.resume()).called(1);

      remoteSync.complete(true);
      await upload;
    });
  });

  group('onAndroidUpload', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      when(() => mockRemoteSyncService.sync()).thenAnswer((_) async => true);
      when(
        () => mockForegroundUploadService.uploadCandidates(
          any(),
          any(),
          callbacks: any(named: 'callbacks'),
          useSequentialUpload: any(named: 'useSequentialUpload'),
        ),
      ).thenAnswer((_) async {});
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    });

    test('embeds the phone-only items', () async {
      await sut.onAndroidUpload(20);

      verify(() => mockPhoneEmbeddingService.embedPhoneOnlyItems()).called(1);
      verifyNever(() => mockEmbedderApi.embedOlderItemsWhenPluggedIn());
    });

    test('embeds the phone-only items when the workstation is unreachable, and asks for a retry', () async {
      when(() => mockRemoteSyncService.sync()).thenAnswer((_) async => false);

      expect(await sut.onAndroidUpload(20), isTrue);

      verify(() => mockPhoneEmbeddingService.embedPhoneOnlyItems()).called(1);
    });

    test('embeds the phone-only items when the workstation cannot be connected to', () async {
      when(() => mockRemoteSyncService.sync()).thenThrow(Exception('HTTP connection failed'));

      expect(await sut.onAndroidUpload(20), isTrue);

      verify(() => mockPhoneEmbeddingService.embedPhoneOnlyItems()).called(1);
    });

    test('asks for a run while plugged in when phone-only items are left', () async {
      when(() => mockPhoneEmbeddingService.embedPhoneOnlyItems()).thenAnswer((_) async => true);

      await sut.onAndroidUpload(20);

      verify(() => mockEmbedderApi.embedOlderItemsWhenPluggedIn()).called(1);
    });

    test('reads the phone\'s albums again when an item arrives while it embeds', () async {
      final embedding = Completer<bool>();
      when(() => mockPhoneEmbeddingService.embedPhoneOnlyItems()).thenAnswer((_) => embedding.future);

      final run = sut.onAndroidUpload(20);
      await pumpEventQueue();
      verify(() => mockLocalSyncService.sync()).called(1);

      sut.onItemsChanged();
      await pumpEventQueue();
      verify(() => mockLocalSyncService.sync()).called(1);

      embedding.complete(false);
      await run;
    });

    test('waits for the albums to be read before it shuts down', () async {
      final embedding = Completer<bool>();
      final reading = Completer<void>();
      final nativeSyncApi = MockNativeSyncApi();
      var isReadAtShutdown = false;
      when(() => nativeSyncApi.cancelHashing()).thenAnswer((_) async {
        isReadAtShutdown = reading.isCompleted;
      });
      when(() => mockPhoneEmbeddingService.embedPhoneOnlyItems()).thenAnswer((_) => embedding.future);
      sut = BackgroundWorkerBgService(
        dataController: MockDataController(),
        apiService: MockApiService(),
        overrides: [...overrides, nativeSyncApiProvider.overrideWithValue(nativeSyncApi)],
      );

      final run = sut.onAndroidUpload(20);
      await pumpEventQueue();
      when(() => mockLocalSyncService.sync()).thenAnswer((_) => reading.future);
      sut.onItemsChanged();
      await pumpEventQueue();
      embedding.complete(false);
      await pumpEventQueue();
      reading.complete();
      await run;

      expect(isReadAtShutdown, isTrue);
    });

    test('asks for no further run once it has been stopped', () async {
      final embedding = Completer<bool>();
      when(() => mockPhoneEmbeddingService.embedPhoneOnlyItems()).thenAnswer((_) => embedding.future);

      final run = sut.onAndroidUpload(20);
      await pumpEventQueue();
      final cancelling = sut.cancel();
      embedding.complete(true);
      await cancelling;
      await run;

      verifyNever(() => mockEmbedderApi.embedOlderItemsWhenPluggedIn());
    });
  });
}
