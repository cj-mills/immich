import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/hash.service.dart';
import 'package:immich_mobile/domain/services/local_sync.service.dart';
import 'package:immich_mobile/domain/services/phone_embedding.service.dart';
import 'package:immich_mobile/domain/services/sync_stream.service.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_api.repository.dart';
import 'package:immich_mobile/providers/api.provider.dart';
import 'package:immich_mobile/providers/infrastructure/cancel.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/model_file.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';

final syncStreamServiceProvider = Provider((ref) {
  final db = ref.watch(driftProvider);
  return SyncStreamService(
    syncApiRepository: ref.watch(syncApiRepositoryProvider),
    syncStreamRepository: db.syncStreamRepository,
    localAssetRepository: db.localAssetRepository,
    trashedLocalAssetRepository: db.trashedLocalAssetRepository,
    assetMediaRepository: ref.watch(assetMediaRepositoryProvider),
    permissionRepository: ref.watch(permissionRepositoryProvider),
    syncMigrationRepository: db.syncMigrationRepository,
    api: ref.watch(apiServiceProvider),
    cancellation: ref.watch(cancellationProvider),
  );
});

final syncApiRepositoryProvider = Provider((ref) => SyncApiRepository(ref.watch(apiServiceProvider)));

final localSyncServiceProvider = Provider((ref) {
  final db = ref.watch(driftProvider);
  return LocalSyncService(
    localAlbumRepository: db.localAlbumRepository,
    trashedLocalAssetRepository: db.trashedLocalAssetRepository,
    assetMediaRepository: ref.watch(assetMediaRepositoryProvider),
    permissionRepository: ref.watch(permissionRepositoryProvider),
    nativeSyncApi: ref.watch(nativeSyncApiProvider),
    cancellation: ref.watch(cancellationProvider),
  );
});

final hashServiceProvider = Provider((ref) {
  final db = ref.watch(driftProvider);
  return HashService(
    localAlbumRepository: db.localAlbumRepository,
    localAssetRepository: db.localAssetRepository,
    nativeSyncApi: ref.watch(nativeSyncApiProvider),
    trashedLocalAssetRepository: db.trashedLocalAssetRepository,
    cancellation: ref.watch(cancellationProvider),
  );
});

const _kUnreadableItemCode = 'unreadable-item';

final phoneEmbeddingServiceProvider = Provider((ref) {
  final embedder = ref.watch(embedderApiProvider);
  final modelFile = ref.watch(modelFileServiceProvider);
  return PhoneEmbeddingService(
    ref.watch(driftProvider).vectorStoreRepository,
    (item) async {
      await modelFile.requireInPlace();
      try {
        return Float32List.fromList(await embedder.embedItem(item.id, item.type == AssetType.video));
      } on PlatformException catch (error) {
        if (error.code == _kUnreadableItemCode) {
          throw UnreadableItemException(error.message ?? '');
        }
        rethrow;
      }
    },
    isPluggedIn: embedder.isPluggedIn,
    cancellation: ref.watch(cancellationProvider),
  );
});
