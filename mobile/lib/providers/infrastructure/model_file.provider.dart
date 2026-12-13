import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/model_file.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/providers/app_life_cycle.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:path_provider/path_provider.dart';

final modelFileServiceProvider = Provider(
  (ref) => ModelFileService(
    folder: getExternalStorageDirectory,
    source: () => modelFileSource(Store.tryGet(StoreKey.serverEndpoint)),
  ),
);

final modelFileProvider = NotifierProvider<ModelFileNotifier, ModelFileStatus>(ModelFileNotifier.new);

/// How far the model file is from being in place, for the app to show.
class ModelFileNotifier extends Notifier<ModelFileStatus> {
  @override
  ModelFileStatus build() => const ModelFileStatus(ModelFileStep.checking);

  /// Brings the model file into place, fetching it from the workstation if it has to, and after a
  /// fetch starts the model and embeds the phone-only items that waited for it.
  Future<void> bring() async {
    var fetched = false;
    await ref
        .read(modelFileServiceProvider)
        .bring(
          onStatus: (status) {
            fetched |= status.step == ModelFileStep.fetching;
            state = status;
          },
        );
    if (fetched) {
      unawaited(ref.read(embedderApiProvider).load().catchError((_) {}));
      unawaited(ref.read(appStateProvider.notifier).embedPhoneOnlyItems());
    }
  }
}
