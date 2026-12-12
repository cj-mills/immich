import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/dao/vector_store.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_stream.repository.dart';
import 'package:openapi/api.dart';

import '../repository_context.dart';

List<double> _vector(double first) => [first, ...List.filled(767, 0.03125)];

SyncAssetMetadataV1 _published(String assetId, List<double> vector, {bool edited = false}) =>
    SyncAssetMetadataV1(assetId: assetId, key: 'combined-vector', value: {'v': vector, 'edited': edited});

void main() {
  late MediumRepositoryContext ctx;
  late SyncStreamRepository sync;
  late VectorStoreRepository sut;

  setUp(() {
    ctx = MediumRepositoryContext();
    sync = SyncStreamRepository(ctx.db);
    sut = VectorStoreRepository(ctx.db);
  });

  tearDown(() async {
    await ctx.dispose();
  });

  Future<String> newItem() async {
    final user = await ctx.newUser();
    return (await ctx.newRemoteAsset(ownerId: user.id)).id;
  }

  test('holds the combined vector that sync delivers for an item', () async {
    final item = await newItem();

    await sync.updateAssetsMetadataV1([_published(item, _vector(0.5))]);

    final stored = await sut.get(item);
    expect(stored!.vector, Float32List.fromList(_vector(0.5)));
    expect(stored.edited, isFalse);
    expect(await sut.count(), 1);
  });

  test('replaces an item\'s vector and edited flag when sync delivers a changed one', () async {
    final item = await newItem();
    await sync.updateAssetsMetadataV1([_published(item, _vector(0.5))]);

    await sync.updateAssetsMetadataV1([_published(item, _vector(-0.25), edited: true)]);

    final stored = await sut.get(item);
    expect(stored!.vector, Float32List.fromList(_vector(-0.25)));
    expect(stored.edited, isTrue);
    expect(await sut.count(), 1);
  });

  test('drops an item\'s vector when the workstation removes it', () async {
    final item = await newItem();
    final other = await newItem();
    await sync.updateAssetsMetadataV1([_published(item, _vector(0.5)), _published(other, _vector(0.75))]);

    await sync.deleteAssetsMetadataV1([SyncAssetMetadataDeleteV1(assetId: item, key: 'combined-vector')]);

    expect(await sut.get(item), isNull);
    expect((await sut.get(other))!.vector.first, 0.75);
  });

  test('drops an item\'s vector when the item is deleted', () async {
    final item = await newItem();
    await sync.updateAssetsMetadataV1([_published(item, _vector(0.5))]);

    await sync.deleteAssetsV1([SyncAssetDeleteV1(assetId: item)]);

    expect(await sut.count(), 0);
  });

  test('keeps only what is under the combined vector\'s key', () async {
    final item = await newItem();
    await sync.updateAssetsMetadataV1([_published(item, _vector(0.5))]);

    await sync.updateAssetsMetadataV1([
      SyncAssetMetadataV1(assetId: item, key: 'mobile-app', value: {'iCloudId': 'abc'}),
      SyncAssetMetadataV1(assetId: item, key: 'another-key', value: {'v': _vector(0.75), 'edited': true}),
    ]);
    await sync.deleteAssetsMetadataV1([SyncAssetMetadataDeleteV1(assetId: item, key: 'mobile-app')]);

    final stored = await sut.get(item);
    expect(stored!.vector.first, 0.5);
    expect(stored.edited, isFalse);
  });

  test('leaves out a value of another shape and holds the rest of what came with it', () async {
    final noVector = await newItem();
    final notNumbers = await newItem();
    final noFlag = await newItem();
    final good = await newItem();

    await sync.updateAssetsMetadataV1([
      SyncAssetMetadataV1(assetId: noVector, key: 'combined-vector', value: {'edited': false}),
      SyncAssetMetadataV1(
        assetId: notNumbers,
        key: 'combined-vector',
        value: {
          'v': ['a', 'b'],
          'edited': false,
        },
      ),
      SyncAssetMetadataV1(assetId: noFlag, key: 'combined-vector', value: {'v': _vector(0.5)}),
      _published(good, _vector(0.75)),
    ]);

    expect(await sut.count(), 1);
    expect((await sut.get(good))!.vector.first, 0.75);
  });

  test('says nothing of the caption of an item it holds no vector for', () async {
    final item = await newItem();

    expect(await sut.watchCaptionMark(item).first, isNull);
  });

  test('says whether an item\'s caption is an edited caption', () async {
    final item = await newItem();
    final other = await newItem();
    await sync.updateAssetsMetadataV1([_published(item, _vector(0.5), edited: true), _published(other, _vector(0.5))]);

    expect(await sut.watchCaptionMark(item).first, (edited: true, newCaptionRequested: false));
    expect(await sut.watchCaptionMark(other).first, (edited: false, newCaptionRequested: false));
  });

  test('remembers that a new caption was requested, for that item alone', () async {
    final item = await newItem();
    final other = await newItem();
    await sync.updateAssetsMetadataV1([
      _published(item, _vector(0.5), edited: true),
      _published(other, _vector(0.5), edited: true),
    ]);

    await sut.markNewCaptionRequested(item);

    expect(await sut.watchCaptionMark(item).first, (edited: true, newCaptionRequested: true));
    expect(await sut.watchCaptionMark(other).first, (edited: true, newCaptionRequested: false));
    expect((await sut.get(item))!.vector.first, 0.5);
  });

  test('forgets the request when sync delivers the item\'s vector again', () async {
    final item = await newItem();
    await sync.updateAssetsMetadataV1([_published(item, _vector(0.5), edited: true)]);
    await sut.markNewCaptionRequested(item);

    await sync.updateAssetsMetadataV1([_published(item, _vector(0.75))]);

    expect(await sut.watchCaptionMark(item).first, (edited: false, newCaptionRequested: false));
  });

  test('is emptied when the server asks for sync to start again', () async {
    final item = await newItem();
    await sync.updateAssetsMetadataV1([_published(item, _vector(0.5))]);

    await sync.reset();

    expect(await sut.count(), 0);
  });
}
