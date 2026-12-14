import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:mocktail/mocktail.dart';

import '../api.mocks.dart';
import '../fixtures/asset.stub.dart';
import '../infrastructure/repository.mock.dart';
import '../mocks/asset_entity.mock.dart';
import '../repository.mocks.dart';
import '../service.mocks.dart';

void main() {
  late ForegroundUploadService sut;
  late MockUploadRepository mockUploadRepository;
  late MockStorageRepository mockStorageRepository;
  late MockBackupRepository mockBackupRepository;
  late MockConnectivityApi mockConnectivityApi;
  late MockAssetMediaRepository mockAssetMediaRepository;
  late MockAssetService mockAssetService;
  late Drift db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async => 'test',
    );
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db));
    await SettingsRepository.ensureInitialized(db);

    await Store.put(StoreKey.serverEndpoint, 'http://demo.immich.app');
    await Store.put(StoreKey.deviceId, 'device-id');

    registerFallbackValue(File('file'));
    registerFallbackValue(<String, String>{});
  });

  setUp(() {
    mockUploadRepository = MockUploadRepository();
    mockStorageRepository = MockStorageRepository();
    mockBackupRepository = MockBackupRepository();
    mockConnectivityApi = MockConnectivityApi();
    mockAssetMediaRepository = MockAssetMediaRepository();
    mockAssetService = MockAssetService();
    when(() => mockAssetService.getLocalAsset(any())).thenAnswer((_) async => null);
    when(() => mockAssetService.stackEditedUpload(any(), any(), any())).thenAnswer((_) async {});

    sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
    );
  });

  List<Map<String, String>> captureFields() {
    final captured = <Map<String, String>>[];
    when(
      () => mockUploadRepository.uploadFile(
        file: any(named: 'file'),
        originalFileName: any(named: 'originalFileName'),
        fields: any(named: 'fields'),
        cancelToken: any(named: 'cancelToken'),
        onProgress: any(named: 'onProgress'),
        logContext: any(named: 'logContext'),
      ),
    ).thenAnswer((invocation) async {
      final fields = invocation.namedArguments[#fields] as Map<String, String>;
      captured.add(Map.of(fields));
      return UploadResult.success(remoteAssetId: 'remote-${captured.length}');
    });
    return captured;
  }

  List<String> captureOriginalFileNames() {
    final captured = <String>[];
    when(
      () => mockUploadRepository.uploadFile(
        file: any(named: 'file'),
        originalFileName: any(named: 'originalFileName'),
        fields: any(named: 'fields'),
        cancelToken: any(named: 'cancelToken'),
        onProgress: any(named: 'onProgress'),
        logContext: any(named: 'logContext'),
      ),
    ).thenAnswer((invocation) async {
      captured.add(invocation.namedArguments[#originalFileName] as String);
      return UploadResult.success(remoteAssetId: 'remote-${captured.length}');
    });
    return captured;
  }

  group('uploadSingleAsset', () {
    test('should upload the motion part hidden and keep the still image visible', () async {
      final asset = LocalAssetStub.image1;
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/still.heic');
      final videoFile = File('/path/to/motion.mov');

      when(() => mockEntity.isLivePhoto).thenReturn(true);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockStorageRepository.getMotionFileForAsset(asset)).thenAnswer((_) async => videoFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'live.heic');

      final captured = captureFields();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      expect(captured, hasLength(2));
      expect(captured[0]['visibility'], equals('hidden'));
      expect(captured[0].containsKey('livePhotoVideoId'), isFalse);
      expect(captured[1].containsKey('visibility'), isFalse);
      expect(captured[1]['livePhotoVideoId'], equals('remote-1'));
    });

    test('should not set visibility for a regular photo', () async {
      final asset = LocalAssetStub.image1;
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/photo.jpg');

      when(() => mockEntity.isLivePhoto).thenReturn(false);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'photo.jpg');

      final captured = captureFields();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      expect(captured, hasLength(1));
      expect(captured[0].containsKey('visibility'), isFalse);
    });

    test('corrects the extension when iOS returns a rendered file for a .dng asset', () async {
      final asset = LocalAssetStub.image1;
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/IMG_6499.jpg');

      when(() => mockEntity.isLivePhoto).thenReturn(false);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'IMG_6499.dng');

      final names = captureOriginalFileNames();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      expect(names, equals(['IMG_6499.jpg']));
    });

    test('keeps the .dng extension for a genuine RAW original', () async {
      final asset = LocalAssetStub.image1;
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/IMG_5210.dng');

      when(() => mockEntity.isLivePhoto).thenReturn(false);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'IMG_5210.dng');

      final names = captureOriginalFileNames();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      expect(names, equals(['IMG_5210.dng']));
    });

    test('borrows the extension from the asset name for an extensionless name (DJI/Fusion)', () async {
      final asset = LocalAssetStub.image1;
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/DJI_0001');

      when(() => mockEntity.isLivePhoto).thenReturn(false);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'DJI_0001');

      final names = captureOriginalFileNames();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      expect(names, equals(['DJI_0001.jpg']));
    });

    test('stacks a plain photo after its upload', () async {
      final asset = LocalAssetStub.image1.copyWith(checksum: 'sha');
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/photo.jpg');

      when(() => mockEntity.isLivePhoto).thenReturn(false);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'photo.jpg');
      captureFields();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      verify(() => mockAssetService.getLocalAsset(asset.id)).called(1);
      verify(() => mockAssetService.stackEditedUpload(asset.localId!, 'remote-1', 'sha')).called(1);
      verifyNoMoreInteractions(mockAssetService);
    });

    test('stacks the still of a live photo, not its video', () async {
      final asset = LocalAssetStub.image1.copyWith(checksum: 'sha');
      final mockEntity = MockAssetEntity();
      final stillFile = File('/path/to/still.heic');
      final videoFile = File('/path/to/motion.mov');

      when(() => mockEntity.isLivePhoto).thenReturn(true);
      when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => mockEntity);
      when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
      when(() => mockStorageRepository.getFileForAsset(asset.id)).thenAnswer((_) async => stillFile);
      when(() => mockStorageRepository.getMotionFileForAsset(asset)).thenAnswer((_) async => videoFile);
      when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => 'live.heic');
      captureFields();

      await sut.uploadSingleAsset(asset, null, callbacks: const UploadCallbacks());

      verify(() => mockAssetService.getLocalAsset(asset.id)).called(1);
      verify(() => mockAssetService.stackEditedUpload(asset.localId!, 'remote-2', 'sha')).called(1);
      verifyNoMoreInteractions(mockAssetService);
    });

    test('does not upload a photo the server already has', () async {
      final asset = LocalAssetStub.image1.copyWith(checksum: 'sha');
      final succeeded = <String>[];
      when(() => mockAssetService.getLocalAsset(asset.id)).thenAnswer((_) async => asset.copyWith(remoteId: 'remote'));

      await sut.uploadSingleAsset(
        asset,
        null,
        callbacks: UploadCallbacks(onSuccess: (_, remoteId) => succeeded.add(remoteId)),
      );

      expect(succeeded, equals(['remote']));
      verify(() => mockAssetService.stackEditedUpload(asset.localId!, 'remote', 'sha')).called(1);
      verifyZeroInteractions(mockStorageRepository);
      verifyZeroInteractions(mockUploadRepository);
    });
  });

  group('uploadCandidates with videos kept off cellular data', () {
    late bool unmetered;
    late List<String> started;
    late Map<String, Completer<UploadResult>> videoUploads;
    late List<String> succeeded;
    late List<String> failed;
    late List<String> stoppedForWifi;
    late List<String> progressed;
    late Map<String, void Function(int, int)> sendProgress;
    late UploadCallbacks callbacks;

    LocalAsset video(String id) => LocalAsset(
      id: id,
      name: '$id.mp4',
      type: AssetType.video,
      createdAt: DateTime(2025),
      updatedAt: DateTime(2025, 2),
      playbackStyle: AssetPlaybackStyle.video,
      isEdited: false,
    );

    LocalAsset photo(String id) => LocalAssetStub.image1.copyWith(id: id, name: '$id.jpg');

    void candidates(List<LocalAsset> assets) {
      when(() => mockBackupRepository.getCandidates('user')).thenAnswer((_) async => assets);
      for (final asset in assets) {
        final entity = MockAssetEntity();
        when(() => entity.isLivePhoto).thenReturn(false);
        when(() => mockStorageRepository.getAssetEntityForAsset(asset)).thenAnswer((_) async => entity);
        when(() => mockStorageRepository.isAssetAvailableLocally(asset.id)).thenAnswer((_) async => true);
        when(
          () => mockStorageRepository.getFileForAsset(asset.id),
        ).thenAnswer((_) async => File('/path/${asset.name}'));
        when(() => mockAssetMediaRepository.getOriginalFilename(asset.id)).thenAnswer((_) async => asset.name);
      }
    }

    setUp(() async {
      await SettingsRepository.instance.write(SettingsKey.backupUseCellularForPhotos, true);
      await SettingsRepository.instance.write(SettingsKey.backupUseCellularForVideos, false);

      unmetered = true;
      started = [];
      videoUploads = {};
      succeeded = [];
      failed = [];
      stoppedForWifi = [];
      progressed = [];
      sendProgress = {};
      callbacks = UploadCallbacks(
        onProgress: (localId, _, _, _) => progressed.add(localId),
        onSuccess: (localId, _) => succeeded.add(localId),
        onError: (localId, _) => failed.add(localId),
        onStoppedForWifi: stoppedForWifi.add,
      );

      when(() => mockStorageRepository.clearCache()).thenAnswer((_) async {});
      when(() => mockConnectivityApi.getCapabilities()).thenAnswer(
        (_) async => unmetered ? [NetworkCapability.wifi, NetworkCapability.unmetered] : [NetworkCapability.cellular],
      );
      when(
        () => mockUploadRepository.uploadFile(
          file: any(named: 'file'),
          originalFileName: any(named: 'originalFileName'),
          fields: any(named: 'fields'),
          cancelToken: any(named: 'cancelToken'),
          onProgress: any(named: 'onProgress'),
          logContext: any(named: 'logContext'),
        ),
      ).thenAnswer((invocation) {
        final localId = (invocation.namedArguments[#fields] as Map<String, String>)['deviceAssetId']!;
        final cancelToken = invocation.namedArguments[#cancelToken] as Completer<void>?;
        started.add(localId);
        sendProgress[localId] = invocation.namedArguments[#onProgress] as void Function(int, int);
        if (!(invocation.namedArguments[#originalFileName] as String).endsWith('.mp4')) {
          return Future.value(UploadResult.success(remoteAssetId: 'remote-$localId'));
        }
        final upload = videoUploads[localId] = Completer<UploadResult>();
        unawaited(
          cancelToken?.future.then((_) {
            if (!upload.isCompleted) {
              upload.complete(UploadResult.cancelled());
            }
          }),
        );
        return upload.future;
      });
    });

    void finish(String localId) =>
        videoUploads[localId]!.complete(UploadResult.success(remoteAssetId: 'remote-$localId'));

    bool Function() start(FakeAsync async, Completer<void> runToken, {required bool sequential}) {
      var done = false;
      unawaited(
        sut
            .uploadCandidates('user', runToken, callbacks: callbacks, useSequentialUpload: sequential)
            .then((_) => done = true),
      );
      async.flushMicrotasks();
      return () => done;
    }

    test('the background run stops a video after three metered readings in a row, uploads the photo behind it '
        'and skips a later video', () {
      fakeAsync((async) {
        candidates([video('video-1'), photo('photo-1'), video('video-2')]);
        final runToken = Completer<void>();
        final done = start(async, runToken, sequential: true);
        expect(started, ['video-1']);

        unmetered = false;
        async.elapse(const Duration(seconds: 14));
        expect(stoppedForWifi, isEmpty);
        expect(done(), isFalse);

        async.elapse(const Duration(seconds: 1));
        expect(stoppedForWifi, ['video-1']);
        expect(done(), isTrue);
        expect(started, ['video-1', 'photo-1']);
        expect(succeeded, ['photo-1']);
        expect(failed, isEmpty);
        expect(runToken.isCompleted, isFalse);
        expect(sut.shouldAbortUpload, isFalse);
      });
    });

    test('the run with the app open stops each video in flight, uploads the photo behind them '
        'and skips a later video', () {
      fakeAsync((async) {
        candidates([video('video-1'), video('video-2'), video('video-3'), photo('photo-1'), video('video-4')]);
        final runToken = Completer<void>();
        final done = start(async, runToken, sequential: false);
        expect(started, ['video-1', 'video-2', 'video-3']);

        unmetered = false;
        async.elapse(const Duration(seconds: 14));
        expect(stoppedForWifi, isEmpty);

        async.elapse(const Duration(seconds: 1));
        expect(stoppedForWifi, unorderedEquals(['video-1', 'video-2', 'video-3']));
        expect(done(), isTrue);
        expect(started, ['video-1', 'video-2', 'video-3', 'photo-1']);
        expect(succeeded, ['photo-1']);
        expect(failed, isEmpty);
        expect(runToken.isCompleted, isFalse);
        expect(sut.shouldAbortUpload, isFalse);
      });
    });

    for (final sequential in [true, false]) {
      final run = sequential ? 'the background run' : 'the run with the app open';

      test('$run stops nothing when a metered reading is followed by an unmetered one', () {
        fakeAsync((async) {
          candidates([video('video-1')]);
          final done = start(async, Completer<void>(), sequential: sequential);

          for (var dropout = 0; dropout < 3; dropout++) {
            unmetered = false;
            async.elapse(const Duration(seconds: 10));
            unmetered = true;
            async.elapse(const Duration(seconds: 5));
          }
          expect(done(), isFalse);

          finish('video-1');
          async.flushMicrotasks();
          expect(done(), isTrue);
          expect(succeeded, ['video-1']);
          expect(stoppedForWifi, isEmpty);
          expect(failed, isEmpty);
        });
      });

      test('$run stops reading the network once the video is uploaded', () {
        fakeAsync((async) {
          candidates([video('video-1')]);
          start(async, Completer<void>(), sequential: sequential);
          finish('video-1');
          async.flushMicrotasks();
          clearInteractions(mockConnectivityApi);

          unmetered = false;
          async.elapse(const Duration(minutes: 1));
          verifyNever(() => mockConnectivityApi.getCapabilities());
          expect(stoppedForWifi, isEmpty);
          expect(async.pendingTimers, isEmpty);
        });
      });

      test('$run still ends when the run is cancelled during a video', () {
        fakeAsync((async) {
          candidates([video('video-1'), photo('photo-1')]);
          final runToken = Completer<void>();
          final done = start(async, runToken, sequential: sequential);

          runToken.complete();
          async.flushMicrotasks();
          expect(done(), isTrue);
          expect(stoppedForWifi, isEmpty);
          expect(failed, isEmpty);
          expect(sut.shouldAbortUpload, isTrue);
          expect(async.pendingTimers, isEmpty);
        });
      });
    }

    test('a run that begins unmetered and turns metered between items skips the next video', () {
      fakeAsync((async) {
        candidates([video('video-1'), video('video-2'), photo('photo-1')]);
        final done = start(async, Completer<void>(), sequential: true);

        unmetered = false;
        finish('video-1');
        async.flushMicrotasks();
        expect(done(), isTrue);
        expect(started, ['video-1', 'photo-1']);
        expect(succeeded, ['video-1', 'photo-1']);
        expect(stoppedForWifi, isEmpty);
        expect(failed, isEmpty);
      });
    });

    test('a stopped video reports no progress from a part of it sent after the stop', () {
      fakeAsync((async) {
        candidates([video('video-1')]);
        start(async, Completer<void>(), sequential: false);
        sendProgress['video-1']!(10, 100);
        expect(progressed, ['video-1']);

        unmetered = false;
        async.elapse(const Duration(seconds: 15));
        expect(stoppedForWifi, ['video-1']);

        sendProgress['video-1']!(20, 100);
        expect(progressed, ['video-1']);
      });
    });

    test('a photo is never stopped while photos may use cellular data', () {
      fakeAsync((async) {
        unmetered = false;
        candidates([photo('photo-1')]);
        final done = start(async, Completer<void>(), sequential: true);
        expect(done(), isTrue);
        expect(succeeded, ['photo-1']);
        verifyNever(() => mockConnectivityApi.getCapabilities());
        expect(async.pendingTimers, isEmpty);
      });
    });
  });
}
