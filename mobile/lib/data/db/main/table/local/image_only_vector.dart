import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/data/db/util/datetime_clamp_type.dart';
import 'package:immich_mobile/data/db/util/defaults_mixin.dart';

class ImageOnlyVectorEntity extends Table with DriftDefaultsMixin {
  TextColumn get assetId => text().references(LocalAssetEntity, #id, onDelete: KeyAction.cascade)();

  BlobColumn get vector => blob()();

  DateTimeColumn get fileUpdatedAt => customType(clampedDateTime)();

  @override
  Set<Column> get primaryKey => {assetId};
}
