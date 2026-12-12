import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/dao/person.dart';
import 'package:immich_mobile/data/db/main/dao/vector_store.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/domain/services/search.service.dart';
import 'package:immich_mobile/infrastructure/repositories/search_api.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_stream.repository.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:immich_mobile/utils/option.dart';
import 'package:mocktail/mocktail.dart';
import 'package:openapi/api.dart' hide AssetVisibility, SearchFilter;

import '../repository_context.dart';

class MockSearchApiRepository extends Mock implements SearchApiRepository {}

SearchFilter _filter({
  String? context,
  String? assetId,
  String? filename,
  bool isArchive = false,
  bool isFavorite = false,
  AssetType mediaType = AssetType.other,
  DateTime? takenAfter,
  DateTime? takenBefore,
  Set<String> people = const {},
}) => SearchFilter(
  context: context,
  assetId: assetId,
  filename: filename,
  people: {for (final id in people) Person(id: id, name: '')},
  location: const SearchLocationFilter(),
  camera: const SearchCameraFilter(),
  date: SearchDateFilter(takenAfter: takenAfter, takenBefore: takenBefore),
  rating: const SearchRatingFilter(),
  display: SearchDisplayFilters(isNotInAlbum: false, isArchive: isArchive, isFavorite: isFavorite),
  mediaType: mediaType,
);

void main() {
  late MediumRepositoryContext ctx;
  late SyncStreamRepository sync;
  late MockSearchApiRepository server;
  late List<String> embedded;
  late Map<String, List<double>> textVectors;
  late SearchService sut;
  late String owner;

  setUp(() async {
    ctx = MediumRepositoryContext();
    sync = SyncStreamRepository(ctx.db);
    server = MockSearchApiRepository();
    embedded = [];
    textVectors = {};
    sut = SearchService(server, VectorStoreRepository(ctx.db), PeopleDatabaseRepository(ctx.db), (text) async {
      embedded.add(text);
      final vector = textVectors[text];
      if (vector == null) {
        throw StateError('no model file');
      }
      return Float32List.fromList(vector);
    });
    owner = (await ctx.newUser()).id;
    registerFallbackValue(_filter());
  });

  tearDown(() async {
    await ctx.dispose();
  });

  void searchTextEmbedsAs(String text, List<double> vector) {
    textVectors['task: search result | query: $text'] = vector;
  }

  Future<String> newItem(
    List<double>? vector, {
    String? checksum,
    DateTime? createdAt,
    DateTime? deletedAt,
    AssetType? type,
    AssetVisibility? visibility,
    bool? isFavorite,
  }) async {
    final item = await ctx.newRemoteAsset(
      ownerId: owner,
      checksum: checksum,
      createdAt: createdAt,
      deletedAt: deletedAt,
      type: type,
      visibility: visibility,
      isFavorite: isFavorite,
    );
    if (vector != null) {
      await sync.updateAssetsMetadataV1([
        SyncAssetMetadataV1(assetId: item.id, key: 'combined-vector', value: {'v': vector, 'edited': false}),
      ]);
    }
    return item.id;
  }

  Future<List<String>> search(SearchFilter filter, [int page = 1]) async {
    final result = await sut.search(filter, page);
    return [for (final asset in result?.assets ?? const <BaseAsset>[]) (asset as RemoteAsset).id];
  }

  test('returns the items whose vectors are nearest the search text\'s, nearest first', () async {
    final far = await newItem([0, 0, 1]);
    final nearest = await newItem([1, 0, 0]);
    final near = await newItem([0.8, 0.6, 0]);
    searchTextEmbedsAs('a snake in the grass', [1, 0, 0]);

    expect(await search(_filter(context: 'a snake in the grass')), [nearest, near, far]);
  });

  test('embeds the search text behind the workstation\'s search prefix and asks the server nothing', () async {
    await newItem([1, 0, 0]);
    searchTextEmbedsAs('birthday cake', [1, 0, 0]);

    await search(_filter(context: 'birthday cake'));

    expect(embedded, ['task: search result | query: birthday cake']);
    verifyZeroInteractions(server);
  });

  test('leaves out items with no vector, items in the trash and archived items', () async {
    final found = await newItem([1, 0, 0]);
    await newItem(null);
    await newItem([1, 0, 0], deletedAt: DateTime(2026, 12, 1));
    await newItem([1, 0, 0], visibility: AssetVisibility.archive);
    searchTextEmbedsAs('cake', [1, 0, 0]);

    expect(await search(_filter(context: 'cake')), [found]);
  });

  test('searches the archive alone when the filter asks for it', () async {
    await newItem([1, 0, 0]);
    final archived = await newItem([1, 0, 0], visibility: AssetVisibility.archive);
    searchTextEmbedsAs('cake', [1, 0, 0]);

    expect(await search(_filter(context: 'cake', isArchive: true)), [archived]);
  });

  test('keeps to the filter\'s media type, favourites and dates', () async {
    final photo = await newItem([1, 0, 0], createdAt: DateTime(2026, 6, 1));
    final video = await newItem([0.8, 0.6, 0], type: AssetType.video, createdAt: DateTime(2026, 7, 1));
    final favourite = await newItem([0.6, 0.8, 0], isFavorite: true, createdAt: DateTime(2026, 8, 1));
    searchTextEmbedsAs('cake', [1, 0, 0]);

    expect(await search(_filter(context: 'cake', mediaType: AssetType.video)), [video]);
    expect(await search(_filter(context: 'cake', mediaType: AssetType.image)), [photo, favourite]);
    expect(await search(_filter(context: 'cake', isFavorite: true)), [favourite]);
    expect(await search(_filter(context: 'cake', takenAfter: DateTime(2026, 6, 15))), [video, favourite]);
    expect(await search(_filter(context: 'cake', takenBefore: DateTime(2026, 7, 15))), [photo, video]);
  });

  test('gives 100 items a page and says when there is no further page', () async {
    final items = <String>[];
    for (var i = 0; i < 150; i++) {
      items.add(await newItem([1 - i / 1000, 0, 0]));
    }
    searchTextEmbedsAs('cake', [1, 0, 0]);

    final first = await sut.search(_filter(context: 'cake'), 1);
    final second = await sut.search(_filter(context: 'cake'), 2);

    expect(first!.assets.map((asset) => (asset as RemoteAsset).id), items.sublist(0, 100));
    expect(first.nextPage, 2);
    expect(second!.assets.map((asset) => (asset as RemoteAsset).id), items.sublist(100));
    expect(second.nextPage, isNull);
    expect(await sut.search(_filter(context: 'cake'), 3), isNull);
  });

  test('names the phone\'s own file for an item the phone holds', () async {
    await newItem([1, 0, 0], checksum: 'on-the-phone');
    await newItem([0, 1, 0], checksum: 'workstation-only');
    final file = await ctx.newLocalAsset(checksum: 'on-the-phone');
    await ctx.newLocalAsset(checksum: 'on-the-phone');
    searchTextEmbedsAs('cake', [1, 0, 0]);

    final result = await sut.search(_filter(context: 'cake'), 1);

    expect(result!.assets, hasLength(2));
    expect(result.assets.first.localId, isNotNull);
    expect((result.assets.first as RemoteAsset).checksum, file.checksum);
    expect(result.assets.last.localId, isNull);
  });

  test('ranks by an item\'s own vector when asked for items similar to it', () async {
    final far = await newItem([1, 0, 0]);
    final item = await newItem([0, 0, 1]);
    final near = await newItem([0, 0.6, 0.8]);

    expect(await search(_filter(assetId: item)), [item, near, far]);
    expect(embedded, isEmpty);
  });

  test('leaves out a vector of another length than the search text\'s', () async {
    final found = await newItem([0, 1, 0]);
    await newItem([1, 0, 0, 0]);
    searchTextEmbedsAs('cake', [1, 0, 0]);

    expect(await search(_filter(context: 'cake')), [found]);
  });

  test('returns nothing when the search text cannot be embedded', () async {
    await newItem([1, 0, 0]);

    expect(await sut.search(_filter(context: 'no vector for this'), 1), isNull);
  });

  test('keeps a search by description to the items that show the filter\'s person', () async {
    final ada = (await ctx.newPerson(ownerId: owner, name: 'Ada')).id;
    final alan = (await ctx.newPerson(ownerId: owner, name: 'Alan')).id;
    final nearest = await newItem([1, 0, 0]);
    final ofAda = await newItem([0.8, 0.6, 0]);
    final ofBoth = await newItem([0.6, 0.8, 0]);
    final ofAlan = await newItem([0, 0, 1]);
    await ctx.newFace(assetId: ofAda, personId: ada);
    await ctx.newFace(assetId: ofBoth, personId: ada);
    await ctx.newFace(assetId: ofBoth, personId: ada);
    await ctx.newFace(assetId: ofBoth, personId: alan);
    await ctx.newFace(assetId: ofAlan, personId: alan);
    searchTextEmbedsAs('at the zoo', [1, 0, 0]);

    expect(await search(_filter(context: 'at the zoo')), [nearest, ofAda, ofBoth, ofAlan]);
    expect(await search(_filter(context: 'at the zoo', people: {ada})), [ofAda, ofBoth]);
    expect(await search(_filter(context: 'at the zoo', people: {ada, alan})), [ofBoth]);
    verifyZeroInteractions(server);
  });

  test('finds a phone-only item under a person only once its backed-up copy shows that person', () async {
    final ada = (await ctx.newPerson(ownerId: owner, name: 'Ada')).id;
    final backedUp = await newItem(null, checksum: 'backed-up');
    await ctx.newFace(assetId: backedUp, personId: ada);
    final tagged = await ctx.newLocalAsset(checksum: 'backed-up');
    final leftOut = await ctx.newLocalAsset(checksumOption: const Option.none());
    final store = VectorStoreRepository(ctx.db);
    await store.putImageOnlyVector(tagged.toDto(), Float32List.fromList([1, 0, 0]));
    await store.putImageOnlyVector(leftOut.toDto(), Float32List.fromList([1, 0, 0]));
    searchTextEmbedsAs('at the zoo', [1, 0, 0]);

    final result = await sut.search(_filter(context: 'at the zoo', people: {ada}), 1);

    expect(result!.assets.map((asset) => (asset as LocalAsset).id), [tagged.id]);
  });

  test('lists the items that show the filter\'s person, newest first, when there is no search text', () async {
    final ada = (await ctx.newPerson(ownerId: owner, name: 'Ada')).id;
    final older = await newItem([1, 0, 0], createdAt: DateTime(2026, 6, 1), checksum: 'on-the-phone');
    final newer = await newItem(null, createdAt: DateTime(2026, 7, 1));
    final video = await newItem([1, 0, 0], createdAt: DateTime(2026, 8, 1), type: AssetType.video);
    final trashed = await newItem([1, 0, 0], deletedAt: DateTime(2026, 12, 1));
    await newItem([1, 0, 0], createdAt: DateTime(2026, 9, 1));
    for (final item in [older, newer, video, trashed]) {
      await ctx.newFace(assetId: item, personId: ada);
    }
    await ctx.newLocalAsset(checksum: 'on-the-phone');

    final result = await sut.search(_filter(people: {ada}), 1);

    expect(result!.assets.map((asset) => (asset as RemoteAsset).id), [video, newer, older]);
    expect(result.assets.last.localId, isNotNull);
    expect(result.nextPage, isNull);
    expect(await search(_filter(people: {ada}, mediaType: AssetType.image)), [newer, older]);
    verifyZeroInteractions(server);
    expect(embedded, isEmpty);
  });

  group('the people a typed text names', () {
    Future<String> newPersonShown(String name, {int times = 1, bool isHidden = false, DateTime? deletedAt}) async {
      final person = await ctx.newPerson(ownerId: owner, name: name, isHidden: isHidden);
      for (var i = 0; i < times; i++) {
        await ctx.newFace(
          assetId: await newItem(null, deletedAt: deletedAt),
          personId: person.id,
        );
      }
      return person.id;
    }

    Future<List<String>> named(String text) async => [for (final person in await sut.peopleNamed(text)) person.id];

    test('are those whose name, or a word of it, starts with the text, whatever its case and accents', () async {
      final ada = await newPersonShown('Ada Byron');
      final chloe = await newPersonShown('Chloé');
      await newPersonShown('Nevada');

      expect(await named('ad'), [ada]);
      expect(await named(' ADA '), [ada]);
      expect(await named('ada by'), [ada]);
      expect(await named('byron'), [ada]);
      expect(await named('chloe'), [chloe]);
      expect(await named('ada byron at the zoo'), [ada]);
      expect(await named('snake'), isEmpty);
    });

    test('are those whose first name is among the words of a longer text', () async {
      final ada = await newPersonShown('Ada Byron');
      await newPersonShown('Mary Lee');

      expect(await named('ada at the zoo'), [ada]);
      expect(await named('the zoo with Ada'), [ada]);
      expect(await named('an armada at the zoo'), isEmpty);
      expect(await named('lee at the zoo'), isEmpty);
    });

    test('are none until two letters are typed', () async {
      await newPersonShown('Ada');

      expect(await named(''), isEmpty);
      expect(await named('e'), isEmpty);
    });

    test('leave out face groups with no name, hidden people and people with no item to show', () async {
      await newPersonShown('', times: 5);
      await newPersonShown('Adam', isHidden: true);
      await newPersonShown('Adele', deletedAt: DateTime(2026, 12, 1));
      await ctx.newPerson(ownerId: owner, name: 'Adrian');
      final ada = await newPersonShown('Ada');

      expect(await named('ad'), [ada]);
    });

    test('come with a name that starts with the text first, then the person with most faces, three at most', () async {
      final once = await newPersonShown('Ada A');
      final thrice = await newPersonShown('Ada B', times: 3);
      final twice = await newPersonShown('Ada C', times: 2);
      await newPersonShown('Ada D');

      expect((await named('ada')).take(2), [thrice, twice]);
      expect(await named('ada'), hasLength(3));
      expect((await named('ada a')).first, once);
    });

    test('ask the server nothing and embed nothing', () async {
      await newPersonShown('Ada');

      await named('ada');

      verifyZeroInteractions(server);
      expect(embedded, isEmpty);
    });
  });

  test('asks the server for people with a filter the phone cannot keep to', () async {
    final ada = (await ctx.newPerson(ownerId: owner, name: 'Ada')).id;
    when(() => server.search(any(), any())).thenAnswer((_) async => null);
    final inParis = _filter(people: {ada}).copyWith(location: const SearchLocationFilter(city: 'Paris'));

    await sut.search(inParis, 1);

    verify(() => server.search(inParis, 1)).called(1);
  });

  test('still asks the server when there is no search text to embed', () async {
    when(() => server.search(any(), any())).thenAnswer((_) async => null);

    await sut.search(_filter(filename: 'IMG_0001'), 1);

    verify(() => server.search(any(), 1)).called(1);
    expect(embedded, isEmpty);
  });
}
