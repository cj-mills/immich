import 'dart:async';
import 'dart:typed_data';

import 'package:immich_mobile/data/db/main/dao/vector_store.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:logging/logging.dart';

const _batchSize = 50;

typedef ItemEmbedder = Future<Float32List> Function(LocalAsset item);

/// Thrown by an [ItemEmbedder] for an item whose photo or video the phone cannot decode.
class UnreadableItemException implements Exception {
  final String message;

  const UnreadableItemException(this.message);

  @override
  String toString() => 'UnreadableItemException: $message';
}

class PhoneEmbeddingService {
  final _log = Logger('PhoneEmbeddingService');
  final VectorStoreRepository _vectorStore;
  final ItemEmbedder _embedItem;
  final Completer<void>? _cancellation;

  PhoneEmbeddingService(this._vectorStore, this._embedItem, {this._cancellation});

  bool get _isCancelled => _cancellation?.isCompleted ?? false;

  /// Gives every phone-only item an image-only vector in the vector store, the most recent item
  /// first and again when its file has changed, and drops the phone's vector of each item whose
  /// combined vector has arrived. An item the phone cannot read is marked and not tried again. Any
  /// other failure ends the run, and the next run carries on from there.
  Future<void> embedPhoneOnlyItems() async {
    try {
      await _vectorStore.dropReplacedImageOnlyVectors();

      var embedded = 0;
      final watch = Stopwatch()..start();
      while (!_isCancelled) {
        final items = await _vectorStore.phoneOnlyItemsWithoutVector(limit: _batchSize);
        if (items.isEmpty) {
          break;
        }
        for (final item in items) {
          if (_isCancelled) {
            break;
          }
          Float32List vector;
          try {
            vector = await _embedItem(item);
          } on UnreadableItemException catch (error) {
            _log.warning('Marked ${item.name} as unreadable: ${error.message}');
            vector = Float32List(0);
          }
          await _vectorStore.putImageOnlyVector(item, vector);
          embedded++;
        }
      }
      if (embedded > 0) {
        _log.info('Embedded $embedded phone-only items in ${watch.elapsedMilliseconds}ms');
      }
    } catch (error, stack) {
      _log.severe('Embedding phone-only items stopped', error, stack);
    }
  }
}
