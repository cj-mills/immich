import 'dart:convert';
import 'dart:io';

import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/search.service.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:path_provider/path_provider.dart';

/// Runs the search texts listed in `searches.json` in the app's external files folder through
/// [service] and writes `search-results.json` beside it: for each text, the checksums and the file
/// names of the first page of items, best first, and the milliseconds the search took. A left-out
/// item has no checksum. It does nothing unless the first file is there and the second is not, so a
/// scoring run is asked for by pushing one file with `adb` and starting the app.
Future<void> scoreSearchesIfAsked(SearchService Function() service) async {
  if (!Platform.isAndroid) {
    return;
  }
  final folder = await getExternalStorageDirectory();
  if (folder == null) {
    return;
  }
  final asked = File('${folder.path}/searches.json');
  final results = File('${folder.path}/search-results.json');
  if (!asked.existsSync() || results.existsSync()) {
    return;
  }

  final search = service();
  final scored = <Map<String, Object?>>[];
  for (final text in (jsonDecode(await asked.readAsString()) as List).cast<String>()) {
    final watch = Stopwatch()..start();
    final found = await search.search(
      SearchFilter(
        context: text,
        people: const {},
        location: const SearchLocationFilter(),
        camera: const SearchCameraFilter(),
        date: const SearchDateFilter(),
        rating: const SearchRatingFilter(),
        display: const SearchDisplayFilters(isNotInAlbum: false, isArchive: false, isFavorite: false),
        mediaType: AssetType.other,
      ),
      1,
    );
    scored.add({
      'query': text,
      'milliseconds': watch.elapsedMilliseconds,
      'checksums': [for (final asset in found?.assets ?? const <BaseAsset>[]) asset.checksum],
      'names': [for (final asset in found?.assets ?? const <BaseAsset>[]) asset.name],
    });
  }
  final written = await File('${results.path}.part').writeAsString(jsonEncode(scored));
  await written.rename(results.path);
}
