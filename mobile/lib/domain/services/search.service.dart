import 'dart:typed_data';

import 'package:immich_mobile/data/db/main/dao/person.dart';
import 'package:immich_mobile/data/db/main/dao/vector_store.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/domain/models/search_result.model.dart';
import 'package:immich_mobile/extensions/asset_extensions.dart';
import 'package:immich_mobile/extensions/string_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/search_api.repository.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:logging/logging.dart';

const kSearchTextPrefix = 'task: search result | query: ';
const _pageSize = 100;
const _peopleNamedAtMost = 3;
const _lettersBeforePeopleAreNamed = 2;

typedef TextEmbedder = Future<Float32List> Function(String text);

class SearchService {
  final _log = Logger("SearchService");
  final SearchApiRepository _searchApiRepository;
  final VectorStoreRepository _vectorStore;
  final PeopleDatabaseRepository _people;
  final TextEmbedder _embedText;

  SearchService(this._searchApiRepository, this._vectorStore, this._people, this._embedText);

  /// The people [text] names, read from the phone: those whose name, or a word of it, starts with
  /// [text], and those whose first name is among the words of [text], whatever the case and the
  /// accents. Those of the first kind come first, and within a kind the person with most faces in
  /// the timeline; there are three at most, and none while [text] is under two letters. Hidden
  /// people and people with no face in the timeline are left out.
  Future<List<Person>> peopleNamed(String text) async {
    final typed = _spelledPlainly(text);
    if (typed.length < _lettersBeforePeopleAreNamed) {
      return const [];
    }

    final startingWithText = <Person>[];
    final firstNameInText = <Person>[];
    for (final person in await _people.watchAll().first) {
      final name = _spelledPlainly(person.name);
      if (name.isEmpty) {
        continue;
      }
      final words = name.split(' ');
      if (name.startsWith(typed) || words.any((word) => word.startsWith(typed))) {
        startingWithText.add(person);
      } else if (' $typed '.contains(' ${words.first} ')) {
        firstNameInText.add(person);
      }
    }
    return [...startingWithText, ...firstNameInText].take(_peopleNamedAtMost).toList();
  }

  /// Page [page] of what [filter] finds. A search by text, or for items similar to one, is ranked
  /// on the phone against the vector store, and kept to the items that show the filter's people. A
  /// search by people alone, or with only filters the phone keeps to, lists their items from the
  /// phone, newest first. Any other search is asked of the server.
  Future<SearchResult?> search(SearchFilter filter, int page) async {
    try {
      final text = filter.context ?? '';
      final similarTo = filter.assetId ?? '';
      if (text.isNotEmpty || similarTo.isNotEmpty) {
        return await _searchOnPhone(filter, page, text: text, similarTo: similarTo);
      }

      if (filter.people.isNotEmpty && _phoneKeepsToAllOf(filter)) {
        final found = await _vectorStore.newest(
          among: _searchedItems(filter),
          offset: (page - 1) * _pageSize,
          limit: _pageSize + 1,
        );
        return _pageOf(found, page);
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
      among: _searchedItems(filter),
      offset: (page - 1) * _pageSize,
      limit: _pageSize + 1,
    );
    return _pageOf(found, page);
  }

  SearchResult? _pageOf(List<BaseAsset> found, int page) {
    if (found.isEmpty) {
      return null;
    }

    final hasMore = found.length > _pageSize;
    return SearchResult(assets: hasMore ? found.sublist(0, _pageSize) : found, nextPage: hasMore ? page + 1 : null);
  }
}

String _spelledPlainly(String text) => text.toLowerCase().removeDiacritics().trim().split(RegExp(r'\s+')).join(' ');

bool _phoneKeepsToAllOf(SearchFilter filter) =>
    [filter.filename, filter.description, filter.ocr].every((asked) => asked?.isEmpty ?? true) &&
    (filter.tags?.isEmpty ?? true) &&
    filter.location == const SearchLocationFilter() &&
    filter.camera == const SearchCameraFilter() &&
    filter.rating.rating.isNone &&
    !filter.display.isNotInAlbum;

SearchedItems _searchedItems(SearchFilter filter) => SearchedItems(
  visibility: filter.display.isArchive ? AssetVisibility.archive : AssetVisibility.timeline,
  type: switch (filter.mediaType) {
    AssetType.image => AssetType.image,
    AssetType.video => AssetType.video,
    _ => null,
  },
  favorite: filter.display.isFavorite,
  takenAfter: filter.date.takenAfter,
  takenBefore: filter.date.takenBefore,
  people: {for (final person in filter.people) person.id},
);
