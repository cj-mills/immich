import 'dart:async';
import 'dart:typed_data';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/search.service.dart';
import 'package:immich_mobile/infrastructure/repositories/search_api.repository.dart';
import 'package:immich_mobile/providers/api.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/model_file.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';

final searchApiRepositoryProvider = Provider((ref) => SearchApiRepository(ref.watch(apiServiceProvider).searchApi));

final searchServiceProvider = Provider((ref) {
  final embedder = ref.watch(embedderApiProvider);
  final modelFile = ref.watch(modelFileServiceProvider);
  unawaited(
    modelFile.isInPlace().then((isInPlace) async => isInPlace ? await embedder.load() : null).catchError((_) {}),
  );

  return SearchService(
    ref.watch(searchApiRepositoryProvider),
    ref.watch(driftProvider).vectorStoreRepository,
    ref.watch(driftProvider).peopleDatabaseRepository,
    (text) async {
      await modelFile.requireInPlace();
      return Float32List.fromList(await embedder.embedText(text));
    },
  );
});
