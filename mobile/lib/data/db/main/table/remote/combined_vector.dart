import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

class CombinedVectorEntity extends Table with DriftDefaultsMixin {
  TextColumn get assetId => text().references(RemoteAssetEntity, #id, onDelete: KeyAction.cascade)();

  BlobColumn get vector => blob()();

  BoolColumn get edited => boolean()();

  BoolColumn get newCaptionRequested => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {assetId};
}
