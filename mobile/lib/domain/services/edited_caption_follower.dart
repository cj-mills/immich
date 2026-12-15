import 'dart:async';

import 'package:immich_mobile/domain/models/combined_vector.model.dart';
import 'package:logging/logging.dart';

/// Asks the workstation for changes after a caption is saved on this phone, until the combined
/// vector the pipeline publishes for the edit has arrived.
class EditedCaptionFollower {
  final Future<bool> Function() _askForChanges;
  final Future<CombinedVector?> Function(String assetId) _held;
  final bool Function() _mayAsk;
  final Duration _interval;
  final Duration _limit;

  final _waiting = <String, _Waiting>{};
  final _log = Logger('EditedCaptionFollower');
  Timer? _nextAsk;

  /// Asks through [askForChanges] and reads the combined vector the phone holds for an item
  /// through [held]. Asks every [interval] for as long as [mayAsk] says so, and for one edit no
  /// longer than [limit].
  EditedCaptionFollower({
    required this._askForChanges,
    required this._held,
    required this._mayAsk,
    this._interval = const Duration(seconds: 15),
    this._limit = const Duration(minutes: 5),
  });

  /// Saves the caption of the item [assetId] with [save] and gives its answer. After a save that
  /// answers true, asks for changes at every interval until the item's combined vector is one
  /// made from an edited caption and is not the one held before the save. Gives up at the limit,
  /// and for every item as soon as it may no longer ask.
  Future<bool> follow(String assetId, Future<bool> Function() save) async {
    final heldAtSave = (await _read(assetId)).vector;
    if (!await save()) {
      return false;
    }

    _waiting.remove(assetId)?.limit.cancel();
    _waiting[assetId] = (heldAtSave: heldAtSave, limit: Timer(_limit, () => _giveUp(assetId)));
    _log.info('Asking for the combined vector of the edited caption of $assetId');
    _nextAsk ??= Timer(_interval, _ask);
    return true;
  }

  /// Stops asking.
  void dispose() {
    _nextAsk?.cancel();
    _nextAsk = null;
    for (final waiting in _waiting.values) {
      waiting.limit.cancel();
    }
    _waiting.clear();
  }

  Future<void> _ask() async {
    if (!_mayAsk()) {
      _log.info('Stopped asking for ${_waiting.length} edited captions: the app may no longer ask');
      dispose();
      return;
    }

    await _askForChanges();

    for (final assetId in _waiting.keys.toList()) {
      final read = await _read(assetId);
      final waiting = _waiting[assetId];
      if (read.isRead && waiting != null && _isForEdit(read.vector, heldAtSave: waiting.heldAtSave)) {
        _log.info('The combined vector of the edited caption of $assetId has arrived');
        waiting.limit.cancel();
        _waiting.remove(assetId);
      }
    }

    _nextAsk = _waiting.isEmpty ? null : Timer(_interval, _ask);
  }

  void _giveUp(String assetId) {
    _log.info('Gave up asking for the combined vector of the edited caption of $assetId');
    _waiting.remove(assetId);
    if (_waiting.isEmpty && _nextAsk?.isActive == true) {
      _nextAsk?.cancel();
      _nextAsk = null;
    }
  }

  Future<({bool isRead, CombinedVector? vector})> _read(String assetId) async {
    try {
      return (isRead: true, vector: await _held(assetId));
    } catch (error, stack) {
      _log.warning('Failed to read the combined vector of $assetId', error, stack);
      return (isRead: false, vector: null);
    }
  }
}

typedef _Waiting = ({CombinedVector? heldAtSave, Timer limit});

bool _isForEdit(CombinedVector? held, {required CombinedVector? heldAtSave}) {
  if (held == null || !held.edited) {
    return false;
  }
  if (heldAtSave == null || !heldAtSave.edited || heldAtSave.vector.length != held.vector.length) {
    return true;
  }
  for (var i = 0; i < held.vector.length; i++) {
    if (held.vector[i] != heldAtSave.vector[i]) {
      return true;
    }
  }
  return false;
}
