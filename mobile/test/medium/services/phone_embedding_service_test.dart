import 'dart:async';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/dao/person.dart';
import 'package:immich_mobile/data/db/main/dao/vector_store.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/services/phone_embedding.service.dart';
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
  bool isArchive = false,
  bool isFavorite = false,
  AssetType mediaType = AssetType.other,
  DateTime? takenAfter,
  DateTime? takenBefore,
}) => SearchFilter(
  context: 'cake',
  people: const {},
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
  late VectorStoreRepository store;
  late Map<String, List<double>> imageVectors;
  late List<String> embedded;
  late Exception? failure;
  late Completer<void> cancellation;
  late bool isPluggedIn;
  late int? unplugAfter;
  late PhoneEmbeddingService sut;
  late SearchService searchService;
  late String owner;

  setUp(() async {
    ctx = MediumRepositoryContext();
    sync = SyncStreamRepository(ctx.db);
    store = VectorStoreRepository(ctx.db);
    imageVectors = {};
    embedded = [];
    failure = null;
    cancellation = Completer<void>();
    isPluggedIn = true;
    unplugAfter = null;
    sut = PhoneEmbeddingService(
      store,
      (item) async {
        embedded.add(item.id);
        if (embedded.length == unplugAfter) {
          isPluggedIn = false;
        }
        if (failure != null) {
          throw failure!;
        }
        final vector = imageVectors[item.id];
        if (vector == null) {
          throw const UnreadableItemException('not an image');
        }
        return Float32List.fromList(vector);
      },
      isPluggedIn: () async => isPluggedIn,
      now: () => DateTime(2026, 12, 12, 9),
      cancellation: cancellation,
    );
    searchService = SearchService(
      MockSearchApiRepository(),
      store,
      PeopleDatabaseRepository(ctx.db),
      (text) async => Float32List.fromList(const [1, 0, 0]),
    );
    owner = (await ctx.newUser()).id;
  });

  tearDown(() async {
    await ctx.dispose();
  });

  Future<String> newPhoneItem(
    List<double>? vector, {
    String? checksum,
    DateTime? createdAt,
    DateTime? updatedAt,
    AssetType? type,
    bool? isFavorite,
  }) async {
    final item = await ctx.newLocalAsset(
      updatedAt: updatedAt,
      checksum: checksum,
      checksumOption: checksum == null ? const Option.none() : null,
      createdAt: createdAt,
      type: type,
      isFavorite: isFavorite,
    );
    if (vector != null) {
      imageVectors[item.id] = vector;
    }
    return item.id;
  }

  Future<String> newBackedUpItem(String checksum, {List<double>? combinedVector, DateTime? deletedAt}) async {
    final item = await ctx.newRemoteAsset(ownerId: owner, checksum: checksum, deletedAt: deletedAt);
    if (combinedVector != null) {
      await sync.updateAssetsMetadataV1([
        SyncAssetMetadataV1(assetId: item.id, key: 'combined-vector', value: {'v': combinedVector, 'edited': false}),
      ]);
    }
    return item.id;
  }

  Future<List<BaseAsset>> search([SearchFilter? filter]) async =>
      (await searchService.search(filter ?? _filter(), 1))?.assets ?? const [];

  Future<List<String?>> searchLocalIds([SearchFilter? filter]) async => [
    for (final item in await search(filter)) item.localId,
  ];

  test('a left-out item, which has no checksum, is found by search once the phone has embedded it', () async {
    final item = await newPhoneItem([1, 0, 0]);

    expect(await search(), isEmpty);

    await sut.embedPhoneOnlyItems();

    final found = await search();
    expect(found, hasLength(1));
    expect(found.single, isA<LocalAsset>());
    expect(found.single.localId, item);
  });

  test('ranks phone-only items among backed-up items by how near each vector is', () async {
    final near = await newPhoneItem([0.8, 0.6, 0]);
    final nearest = await newBackedUpItem('a', combinedVector: [1, 0, 0]);
    final far = await newBackedUpItem('b', combinedVector: [0, 0, 1]);

    await sut.embedPhoneOnlyItems();

    final found = await search();
    expect(found.map((item) => item.remoteId ?? item.localId), [nearest, near, far]);
  });

  test(
    'an item backed up but not yet processed is found by the phone\'s vector and names its backed-up copy',
    () async {
      final item = await newPhoneItem([1, 0, 0], checksum: 'waiting');
      final copy = await newBackedUpItem('waiting');

      await sut.embedPhoneOnlyItems();

      final found = await search();
      expect(found.single.localId, item);
      expect(found.single.remoteId, copy);
    },
  );

  test('the workstation\'s combined vector replaces the phone\'s when it arrives', () async {
    final item = await newPhoneItem([1, 0, 0], checksum: 'processed-later');
    final other = await newPhoneItem([0.8, 0.6, 0]);
    await sut.embedPhoneOnlyItems();
    expect(await searchLocalIds(), [item, other]);

    final copy = await newBackedUpItem('processed-later', combinedVector: [0, 1, 0]);

    final found = await search();
    expect(found.map((item) => item.localId), [other, item]);
    expect(found.last, isA<RemoteAsset>());
    expect(found.last.remoteId, copy);
  });

  test('does not embed an item the workstation\'s combined vector is already held for', () async {
    await newPhoneItem([1, 0, 0], checksum: 'processed');
    await newBackedUpItem('processed', combinedVector: [0, 1, 0]);

    await sut.embedPhoneOnlyItems();

    expect(embedded, isEmpty);
    expect(await search(), hasLength(1));
  });

  test('embeds an item again when its combined vector has gone after replacing the phone\'s', () async {
    final item = await newPhoneItem([1, 0, 0], checksum: 'removed-from-backup');
    await sut.embedPhoneOnlyItems();
    final copy = await newBackedUpItem('removed-from-backup', combinedVector: [0, 1, 0]);
    await sut.embedPhoneOnlyItems();

    await sync.deleteAssetsMetadataV1([SyncAssetMetadataDeleteV1(assetId: copy, key: 'combined-vector')]);
    expect(await searchLocalIds(), isEmpty);
    await sut.embedPhoneOnlyItems();

    expect(embedded, [item, item]);
    expect(await searchLocalIds(), [item]);
  });

  test('embeds an item again when its file has changed since', () async {
    final item = await newPhoneItem([0, 1, 0], updatedAt: DateTime(2026, 12, 1));
    final other = await newPhoneItem([0.8, 0.6, 0]);
    await sut.embedPhoneOnlyItems();
    expect(await searchLocalIds(), [other, item]);

    imageVectors[item] = [1, 0, 0];
    await (ctx.db.update(
      ctx.db.localAssetEntity,
    )..where((row) => row.id.equals(item))).write(LocalAssetEntityCompanion(updatedAt: Value(DateTime(2026, 12, 11))));
    await sut.embedPhoneOnlyItems();
    await sut.embedPhoneOnlyItems();

    expect(embedded.where((id) => id == item), hasLength(2));
    expect(await searchLocalIds(), [item, other]);
  });

  test('an item whose backed-up copy is in the trash is found by the phone\'s vector', () async {
    final item = await newPhoneItem([1, 0, 0], checksum: 'trashed-copy');
    await newBackedUpItem('trashed-copy', combinedVector: [1, 0, 0], deletedAt: DateTime(2026, 12, 1));

    await sut.embedPhoneOnlyItems();

    expect(await searchLocalIds(), [item]);
  });

  test('embeds the most recent items first and each item once', () async {
    final oldest = await newPhoneItem([1, 0, 0], createdAt: DateTime(2024, 1, 1));
    final newest = await newPhoneItem([1, 0, 0], createdAt: DateTime(2026, 12, 11));
    final middle = await newPhoneItem([1, 0, 0], createdAt: DateTime(2025, 6, 1));

    await sut.embedPhoneOnlyItems();
    await sut.embedPhoneOnlyItems();

    expect(embedded, [newest, middle, oldest]);
  });

  test('embeds every phone-only item when there are more than one batch of them', () async {
    for (var i = 0; i < 120; i++) {
      await newPhoneItem([1, 0, 0]);
    }

    await sut.embedPhoneOnlyItems();

    expect(embedded.toSet(), hasLength(120));
    expect(await search(), hasLength(100));
  });

  test('an item the phone cannot read is found by no search and not tried again', () async {
    final unreadable = await newPhoneItem(null, createdAt: DateTime(2026, 12, 11));
    final readable = await newPhoneItem([1, 0, 0], createdAt: DateTime(2026, 12, 10));

    await sut.embedPhoneOnlyItems();
    await sut.embedPhoneOnlyItems();

    expect(embedded, [unreadable, readable]);
    expect(await searchLocalIds(), [readable]);
  });

  test('stops at any other failure, such as a missing model file, and carries on at the next run', () async {
    final first = await newPhoneItem([1, 0, 0], createdAt: DateTime(2026, 12, 11));
    final second = await newPhoneItem([0.8, 0.6, 0], createdAt: DateTime(2026, 12, 10));
    failure = Exception('no model file');

    await sut.embedPhoneOnlyItems();

    expect(embedded, [first]);
    expect(await search(), isEmpty);

    failure = null;
    await sut.embedPhoneOnlyItems();

    expect(embedded, [first, first, second]);
    expect(await searchLocalIds(), [first, second]);
  });

  test('embeds nothing more once it is cancelled', () async {
    await newPhoneItem([1, 0, 0]);
    cancellation.complete();

    await sut.embedPhoneOnlyItems();

    expect(embedded, isEmpty);
  });

  test('unplugged, embeds only the items of the last 24 hours', () async {
    final old = await newPhoneItem(
      [1, 0, 0],
      createdAt: DateTime(2026, 12, 11, 8),
      updatedAt: DateTime(2026, 12, 11, 8),
    );
    final taken = await newPhoneItem([1, 0, 0], createdAt: DateTime(2026, 12, 11, 10));
    final saved = await newPhoneItem([1, 0, 0], createdAt: DateTime(2019, 5, 1), updatedAt: DateTime(2026, 12, 12, 8));
    isPluggedIn = false;

    await sut.embedPhoneOnlyItems();

    expect(embedded, [taken, saved]);

    isPluggedIn = true;
    await sut.embedPhoneOnlyItems();

    expect(embedded, [taken, saved, old]);
  });

  test('stops the older items when the phone is unplugged, and still embeds a new one', () async {
    final taken = await newPhoneItem([1, 0, 0], createdAt: DateTime(2026, 12, 12, 8));
    final old = [
      for (var day = 9; day >= 1; day--)
        await newPhoneItem([1, 0, 0], createdAt: DateTime(2026, 11, day), updatedAt: DateTime(2026, 11, day)),
    ];
    final saved = await newPhoneItem([1, 0, 0], createdAt: DateTime(2019, 5, 1), updatedAt: DateTime(2026, 12, 12, 8));
    unplugAfter = 3;

    await sut.embedPhoneOnlyItems();

    expect(embedded, [taken, old[0], old[1], saved]);
  });

  test('says whether phone-only items are left without a vector', () async {
    await newPhoneItem([1, 0, 0], createdAt: DateTime(2026, 11, 1), updatedAt: DateTime(2026, 11, 1));
    isPluggedIn = false;

    expect(await sut.embedPhoneOnlyItems(), isTrue);

    isPluggedIn = true;

    expect(await sut.embedPhoneOnlyItems(), isFalse);
  });

  test('says items are left when it is cancelled, and none when it fails', () async {
    await newPhoneItem([1, 0, 0]);
    failure = Exception('no model file');

    expect(await sut.embedPhoneOnlyItems(), isFalse);

    cancellation.complete();

    expect(await sut.embedPhoneOnlyItems(), isTrue);
  });

  test('an item deleted from the phone is no longer found', () async {
    final item = await newPhoneItem([1, 0, 0]);
    await sut.embedPhoneOnlyItems();

    await ctx.db.localAssetEntity.deleteWhere((row) => row.id.equals(item));

    expect(await search(), isEmpty);
  });

  test('keeps phone-only items to the filter\'s media type, favourites and dates, and out of the archive', () async {
    final photo = await newPhoneItem([1, 0, 0], createdAt: DateTime(2026, 6, 1));
    final video = await newPhoneItem([0.8, 0.6, 0], type: AssetType.video, createdAt: DateTime(2026, 7, 1));
    final favourite = await newPhoneItem([0.6, 0.8, 0], isFavorite: true, createdAt: DateTime(2026, 8, 1));
    await sut.embedPhoneOnlyItems();

    expect(await searchLocalIds(_filter(mediaType: AssetType.video)), [video]);
    expect(await searchLocalIds(_filter(mediaType: AssetType.image)), [photo, favourite]);
    expect(await searchLocalIds(_filter(isFavorite: true)), [favourite]);
    expect(await searchLocalIds(_filter(takenAfter: DateTime(2026, 6, 15))), [video, favourite]);
    expect(await searchLocalIds(_filter(takenBefore: DateTime(2026, 7, 15))), [photo, video]);
    expect(await searchLocalIds(_filter(isArchive: true)), isEmpty);
  });
}
