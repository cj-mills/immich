import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/dao/vector_store.drift.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/data/db/main/table/local/image_only_vector.drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.dart';
import 'package:immich_mobile/data/db/main/table/remote/combined_vector.drift.dart';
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

  /// What is known of the caption of the item [assetId], now and whenever it changes, or null
  /// while the store holds no combined vector for the item.
  Stream<CaptionMark?> watchCaptionMark(String assetId) {
    final row = _db.combinedVectorEntity;
    final query = row.selectOnly()
      ..addColumns([row.edited, row.newCaptionRequested])
      ..where(row.assetId.equals(assetId));

    return query
        .map((found) => (edited: found.read(row.edited)!, newCaptionRequested: found.read(row.newCaptionRequested)!))
        .watchSingleOrNull();
  }

  /// Remembers that a new caption was requested for the item [assetId], until sync next delivers
  /// the item's combined vector.
  Future<void> markNewCaptionRequested(String assetId) {
    final update = _db.combinedVectorEntity.update()..where((row) => row.assetId.equals(assetId));
    return update.write(const CombinedVectorEntityCompanion(newCaptionRequested: Value(true)));
  }

  /// How many items have a combined vector.
  Future<int> count() => _db.combinedVectorEntity.count().getSingle();

  /// The items among [among] whose vectors are nearest [query], nearest first, [limit] of them
  /// after the first [offset]. A backed-up item is ranked by its combined vector and a phone-only
  /// item by the image-only vector the phone made. Phone-only items are in no archive, and one is
  /// among the items that show people only as the file of a backed-up item that shows them. Each
  /// backed-up item names the phone's own file when the phone holds one.
  Future<List<BaseAsset>> nearest(
    Float32List query, {
    required SearchedItems among,
    required int offset,
    required int limit,
  }) async {
    final asset = _db.remoteAssetEntity;
    final searched = _isAmong(among);

    final combined = _db.combinedVectorEntity.selectOnly()
      ..addColumns([_db.combinedVectorEntity.assetId, _db.combinedVectorEntity.vector])
      ..join([innerJoin(asset, asset.id.equalsExp(_db.combinedVectorEntity.assetId), useColumns: false)])
      ..where(searched);

    final ranked = <_Ranked>[];
    for (final row in await combined.get()) {
      final score = _dot(row.read(_db.combinedVectorEntity.vector)!, query);
      if (score != null) {
        ranked.add((id: row.read(_db.combinedVectorEntity.assetId)!, score: score, phoneOnly: false));
      }
    }

    final file = _db.localAssetEntity;
    if (among.visibility == AssetVisibility.timeline) {
      var phoneOnly = _replaced.not();
      if (among.people.isNotEmpty) {
        phoneOnly &= existsQuery(
          asset.selectOnly()
            ..addColumns([asset.id])
            ..where(asset.checksum.equalsExp(file.checksum) & searched),
        );
      }
      if (among.type != null) {
        phoneOnly &= file.type.equalsValue(among.type);
      }
      if (among.favorite) {
        phoneOnly &= file.isFavorite.equals(true);
      }
      if (among.takenAfter != null) {
        phoneOnly &= file.createdAt.isBiggerOrEqualValue(among.takenAfter!);
      }
      if (among.takenBefore != null) {
        phoneOnly &= file.createdAt.isSmallerOrEqualValue(among.takenBefore!);
      }

      final imageOnly = _db.imageOnlyVectorEntity.selectOnly()
        ..addColumns([_db.imageOnlyVectorEntity.assetId, _db.imageOnlyVectorEntity.vector])
        ..join([innerJoin(file, file.id.equalsExp(_db.imageOnlyVectorEntity.assetId), useColumns: false)])
        ..where(phoneOnly);

      for (final row in await imageOnly.get()) {
        final score = _dot(row.read(_db.imageOnlyVectorEntity.vector)!, query);
        if (score != null) {
          ranked.add((id: row.read(_db.imageOnlyVectorEntity.assetId)!, score: score, phoneOnly: true));
        }
      }
    }

    ranked.sort((a, b) => b.score.compareTo(a.score));
    final page = ranked.skip(offset).take(limit).toList();
    final backedUpIds = [
      for (final item in page)
        if (!item.phoneOnly) item.id,
    ];
    final phoneOnlyIds = [
      for (final item in page)
        if (item.phoneOnly) item.id,
    ];

    final backedUp = await _backedUp(backedUpIds);

    final onPhone = <String, BaseAsset>{};
    if (phoneOnlyIds.isNotEmpty) {
      final remoteId = subqueryExpression<String>(
        asset.selectOnly()
          ..addColumns([asset.id])
          ..where(asset.checksum.equalsExp(file.checksum))
          ..limit(1),
      );
      final items = file.select().addColumns([remoteId])..where(file.id.isIn(phoneOnlyIds));
      for (final row in await items.get()) {
        final item = row.readTable(file);
        onPhone[item.id] = item.toDto(remoteId: row.read(remoteId));
      }
    }

    return [for (final item in page) ?(item.phoneOnly ? onPhone : backedUp)[item.id]];
  }

  /// The backed-up items among [among], newest first, [limit] of them after the first [offset],
  /// whether or not the store holds a vector for them. Each item names the phone's own file when
  /// the phone holds one.
  Future<List<BaseAsset>> newest({required SearchedItems among, required int offset, required int limit}) async {
    final asset = _db.remoteAssetEntity;
    final page = asset.selectOnly()
      ..addColumns([asset.id])
      ..where(_isAmong(among))
      ..orderBy([OrderingTerm.desc(asset.createdAt), OrderingTerm.desc(asset.id)])
      ..limit(limit, offset: offset);
    final ids = await page.map((row) => row.read(asset.id)!).get();
    final items = await _backedUp(ids);

    return [for (final id in ids) ?items[id]];
  }

  /// The phone-only items that have no image-only vector, or one made before the item's file last
  /// changed, the most recent first, at most [limit] of them. With [since], only the items made or
  /// changed at or after it.
  Future<List<LocalAsset>> phoneOnlyItemsWithoutVector({required int limit, DateTime? since}) {
    final file = _db.localAssetEntity;
    final hasVector = existsQuery(
      _db.imageOnlyVectorEntity.selectOnly()
        ..addColumns([_db.imageOnlyVectorEntity.assetId])
        ..where(
          _db.imageOnlyVectorEntity.assetId.equalsExp(file.id) &
              _db.imageOnlyVectorEntity.fileUpdatedAt.equalsExp(file.updatedAt),
        ),
    );
    var waiting = hasVector.not() & _replaced.not();
    if (since != null) {
      waiting &= file.createdAt.isBiggerOrEqualValue(since) | file.updatedAt.isBiggerOrEqualValue(since);
    }
    final query = file.select()
      ..where((_) => waiting)
      ..orderBy([(row) => OrderingTerm.desc(row.createdAt), (row) => OrderingTerm.desc(row.id)])
      ..limit(limit);

    return query.map((row) => row.toDto()).get();
  }

  /// Keeps [vector] as the image-only vector of the phone's item [item], made from its file as it
  /// was when [item] was read. An empty vector marks an item the phone could not read, which no
  /// search finds.
  Future<void> putImageOnlyVector(LocalAsset item, Float32List vector) {
    final companion = ImageOnlyVectorEntityCompanion(
      vector: Value(Uint8List.sublistView(vector)),
      fileUpdatedAt: Value(item.updatedAt),
    );
    return _db.imageOnlyVectorEntity.insertOne(
      companion.copyWith(assetId: Value(item.id)),
      onConflict: DoUpdate((_) => companion),
    );
  }

  /// Drops the image-only vector of every item the workstation's combined vector has arrived for,
  /// unless the item's backed-up copy is in the trash.
  Future<void> dropReplacedImageOnlyVectors() {
    final file = _db.localAssetEntity;
    final replaced = file.selectOnly()
      ..addColumns([file.id])
      ..where(_replaced);

    return (_db.imageOnlyVectorEntity.delete()..where((row) => row.assetId.isInQuery(replaced))).go();
  }

  Expression<bool> _isAmong(SearchedItems among) {
    final asset = _db.remoteAssetEntity;
    var isAmong = asset.deletedAt.isNull() & asset.visibility.equalsValue(among.visibility);
    if (among.type != null) {
      isAmong &= asset.type.equalsValue(among.type);
    }
    if (among.favorite) {
      isAmong &= asset.isFavorite.equals(true);
    }
    if (among.takenAfter != null) {
      isAmong &= asset.createdAt.isBiggerOrEqualValue(among.takenAfter!);
    }
    if (among.takenBefore != null) {
      isAmong &= asset.createdAt.isSmallerOrEqualValue(among.takenBefore!);
    }
    final face = _db.assetFaceEntity;
    for (final personId in among.people) {
      isAmong &= existsQuery(
        face.selectOnly()
          ..addColumns([face.id])
          ..where(
            face.assetId.equalsExp(asset.id) &
                face.personId.equals(personId) &
                face.isVisible.equals(true) &
                face.deletedAt.isNull(),
          ),
      );
    }
    return isAmong;
  }

  Future<Map<String, BaseAsset>> _backedUp(List<String> ids) async {
    final backedUp = <String, BaseAsset>{};
    if (ids.isEmpty) {
      return backedUp;
    }
    final asset = _db.remoteAssetEntity;
    final file = _db.localAssetEntity;
    final localId = subqueryExpression<String>(
      file.selectOnly()
        ..addColumns([file.id])
        ..where(file.checksum.equalsExp(asset.checksum))
        ..limit(1),
    );
    final items = asset.select().addColumns([localId])..where(asset.id.isIn(ids));
    for (final row in await items.get()) {
      final item = row.readTable(asset);
      backedUp[item.id] = item.toDto(localId: row.read(localId));
    }
    return backedUp;
  }

  Expression<bool> get _replaced {
    final asset = _db.remoteAssetEntity;
    return existsQuery(
      asset.selectOnly()
        ..addColumns([asset.id])
        ..join([
          innerJoin(_db.combinedVectorEntity, _db.combinedVectorEntity.assetId.equalsExp(asset.id), useColumns: false),
        ])
        ..where(asset.checksum.equalsExp(_db.localAssetEntity.checksum) & asset.deletedAt.isNull()),
    );
  }
}

/// The items a search is kept to: those outside the trash, of [visibility], and of [type],
/// [favorite], taken at or after [takenAfter] and at or before [takenBefore] where given, that
/// show every person whose id is in [people].
class SearchedItems {
  final AssetVisibility visibility;
  final AssetType? type;
  final bool favorite;
  final DateTime? takenAfter;
  final DateTime? takenBefore;
  final Set<String> people;

  const SearchedItems({
    required this.visibility,
    this.type,
    this.favorite = false,
    this.takenAfter,
    this.takenBefore,
    this.people = const {},
  });
}

typedef _Ranked = ({String id, double score, bool phoneOnly});

double? _dot(Uint8List stored, Float32List query) {
  final vector = CombinedVector.fromBytes(stored, edited: false).vector;
  if (vector.length != query.length) {
    return null;
  }
  var score = 0.0;
  for (var i = 0; i < vector.length; i++) {
    score += vector[i] * query[i];
  }
  return score;
}
