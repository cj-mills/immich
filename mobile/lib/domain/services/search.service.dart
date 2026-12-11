import 'dart:typed_data';

import 'package:immich_mobile/data/db/main/dao/vector_store.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/search_result.model.dart';
import 'package:immich_mobile/extensions/asset_extensions.dart';
import 'package:immich_mobile/extensions/string_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/search_api.repository.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:logging/logging.dart';

const kSearchTextPrefix = 'task: search result | query: ';
const _pageSize = 100;

typedef TextEmbedder = Future<Float32List> Function(String text);

class SearchService {
  final _log = Logger("SearchService");
  final SearchApiRepository _searchApiRepository;
  final VectorStoreRepository _vectorStore;
  final TextEmbedder _embedText;

  SearchService(this._searchApiRepository, this._vectorStore, this._embedText);

  /// Page [page] of what [filter] finds. A search by text, or for items similar to one, is ranked
  /// on the phone against the vector store; any other search is asked of the server.
  Future<SearchResult?> search(SearchFilter filter, int page) async {
    try {
      final text = filter.context ?? '';
      final similarTo = filter.assetId ?? '';
      if (text.isNotEmpty || similarTo.isNotEmpty) {
        return await _searchOnPhone(filter, page, text: text, similarTo: similarTo);
      }

      final response = await _searchApiRepository.search(filter, page);

      if (response == null || response.assets.items.isEmpty) {
        return null;
      }

      return SearchResult(
        assets: response.assets.items.map((e) => e.toDto()).toList(),
        nextPage: response.assets.nextPage?.toInt(),
      );
    } catch (error, stackTrace) {
      _log.severe("Failed to search for assets", error, stackTrace);
    }
    return null;
  }

  Future<SearchResult?> _searchOnPhone(
    SearchFilter filter,
    int page, {
    required String text,
    required String similarTo,
  }) async {
    final query = text.isNotEmpty
        ? await _embedText('$kSearchTextPrefix$text')
        : (await _vectorStore.get(similarTo))?.vector;
    if (query == null) {
      return null;
    }

    final found = await _vectorStore.nearest(
      query,
      visibility: filter.display.isArchive ? AssetVisibility.archive : AssetVisibility.timeline,
      type: switch (filter.mediaType) {
        AssetType.image => AssetType.image,
        AssetType.video => AssetType.video,
        _ => null,
      },
      favorite: filter.display.isFavorite,
      takenAfter: filter.date.takenAfter,
      takenBefore: filter.date.takenBefore,
      offset: (page - 1) * _pageSize,
      limit: _pageSize + 1,
    );
    if (found.isEmpty) {
      return null;
    }

    final hasMore = found.length > _pageSize;
    return SearchResult(assets: hasMore ? found.sublist(0, _pageSize) : found, nextPage: hasMore ? page + 1 : null);
  }
}
