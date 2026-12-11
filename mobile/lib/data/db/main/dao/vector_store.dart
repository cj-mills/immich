import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/dao/vector_store.drift.dart';
import 'package:immich_mobile/data/db/main/database.dart';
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
}
