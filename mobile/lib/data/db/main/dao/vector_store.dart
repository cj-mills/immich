import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/dao/vector_store.drift.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/combined_vector.model.dart';

@DriftAccessor()
class VectorStoreRepository extends DatabaseAccessor<Drift> with $VectorStoreRepositoryMixin {
  VectorStoreRepository(super.attachedDatabase);

  Drift get _db => attachedDatabase;

  /// The combined vector held for the item [assetId], if any.
  Future<CombinedVector?> get(String assetId) async {
    final query = _db.select(_db.combinedVectorEntity)..where((row) => row.assetId.equals(assetId));

    final row = await query.getSingleOrNull();
    return row == null ? null : CombinedVector.fromBytes(row.vector, edited: row.edited);
  }

  /// How many items have a combined vector.
  Future<int> count() => _db.combinedVectorEntity.count().getSingle();

  /// The items whose combined vectors are nearest [query], nearest first, [limit] of them after
  /// the first [offset]. Items in the trash are left out, as are those of another [visibility]
  /// and those outside [type], [favorite], [takenAfter] and [takenBefore] where given. Each item
  /// names the phone's own file when the phone holds one.
  Future<List<RemoteAsset>> nearest(
    Float32List query, {
    required AssetVisibility visibility,
    AssetType? type,
    bool favorite = false,
    DateTime? takenAfter,
    DateTime? takenBefore,
    required int offset,
    required int limit,
  }) async {
    final asset = _db.remoteAssetEntity;
    var searched = asset.deletedAt.isNull() & asset.visibility.equalsValue(visibility);
    if (type != null) {
      searched &= asset.type.equalsValue(type);
    }
    if (favorite) {
      searched &= asset.isFavorite.equals(true);
    }
    if (takenAfter != null) {
      searched &= asset.createdAt.isBiggerOrEqualValue(takenAfter);
    }
    if (takenBefore != null) {
      searched &= asset.createdAt.isSmallerOrEqualValue(takenBefore);
    }

    final vectors = _db.combinedVectorEntity.selectOnly()
      ..addColumns([_db.combinedVectorEntity.assetId, _db.combinedVectorEntity.vector])
      ..join([innerJoin(asset, asset.id.equalsExp(_db.combinedVectorEntity.assetId), useColumns: false)])
      ..where(searched);

    final ids = <String>[];
    final scores = <double>[];
    for (final row in await vectors.get()) {
      final vector = CombinedVector.fromBytes(row.read(_db.combinedVectorEntity.vector)!, edited: false).vector;
      if (vector.length != query.length) {
        continue;
      }
      var score = 0.0;
      for (var i = 0; i < vector.length; i++) {
        score += vector[i] * query[i];
      }
      ids.add(row.read(_db.combinedVectorEntity.assetId)!);
      scores.add(score);
    }

    final order = List.generate(ids.length, (i) => i)..sort((a, b) => scores[b].compareTo(scores[a]));
    final page = [for (final i in order.skip(offset).take(limit)) ids[i]];
    if (page.isEmpty) {
      return const [];
    }

    final localId = subqueryExpression<String>(
      _db.localAssetEntity.selectOnly()
        ..addColumns([_db.localAssetEntity.id])
        ..where(_db.localAssetEntity.checksum.equalsExp(asset.checksum))
        ..limit(1),
    );
    final items = asset.select().addColumns([localId])..where(asset.id.isIn(page));
    final byId = {
      for (final row in await items.get()) row.read(asset.id)!: row.readTable(asset).toDto(localId: row.read(localId)),
    };

    return [for (final id in page) ?byId[id]];
  }
}
