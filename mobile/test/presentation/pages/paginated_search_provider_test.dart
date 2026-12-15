import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/search_result.model.dart';
import 'package:immich_mobile/domain/services/search.service.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:immich_mobile/presentation/pages/search/paginated_search.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../../infrastructure/repository.mock.dart';
import '../../unit/factories/remote_asset_factory.dart';

class _MockSearchService extends Mock implements SearchService {}

const _filter = SearchFilter(
  context: 'a retirement party',
  people: {},
  location: SearchLocationFilter(),
  camera: SearchCameraFilter(),
  date: SearchDateFilter(),
  rating: SearchRatingFilter(),
  display: SearchDisplayFilters(isNotInAlbum: false, isArchive: false, isFavorite: false),
  mediaType: AssetType.other,
);

void main() {
  test('a search entered again while it is still running shows only the later results', () async {
    registerFallbackValue(AssetVisibility.timeline);
    final searchService = _MockSearchService();
    final assets = MockRemoteAssetRepository();
    when(() => assets.watchDeletedAssetIds(any(), any())).thenAnswer((_) => Stream.value(const <String>{}));
    final earlier = Completer<SearchResult?>();
    final answers = <Future<SearchResult?>>[
      earlier.future,
      Future.value(SearchResult(assets: [RemoteAssetFactory.create()])),
    ];
    when(() => searchService.search(_filter, 1)).thenAnswer((_) => answers.removeAt(0));
    final sut = PaginatedSearchNotifier(searchService, assets);
    addTearDown(sut.dispose);

    final first = sut.search(_filter);
    sut.clear();
    await sut.search(_filter);
    earlier.complete(SearchResult(assets: [RemoteAssetFactory.create()]));
    await first;
    await pumpEventQueue();

    expect(sut.state.assets, hasLength(1));
  });
}
