import 'dart:async';

import 'package:immich_mobile/domain/models/combined_vector.model.dart';
import 'package:logging/logging.dart';

/// Asks the workstation for changes after a caption is saved on this phone, until the combined
/// vector the pipeline publishes for the edit has arrived.
class EditedCaptionFollower {
  final Future<bool> Function() _askForChanges;
  final Future<CombinedVector?> Function(String assetId) _held;
  final bool Function() _isInFront;
  final DateTime Function() _now;
  final Duration _interval;
  final Duration _limit;

  final _waiting = <String, _Waiting>{};
  final _log = Logger('EditedCaptionFollower');
  Timer? _nextAsk;
  bool _isPaused = false;

  /// Asks through [askForChanges] and reads the combined vector the phone holds for an item
  /// through [held]. Asks every [interval] while [isInFront] says the app is in front, and for
  /// one edit no longer than [limit] from its save, by the time [now] gives.
  EditedCaptionFollower({
    required this._askForChanges,
    required this._held,
    required this._isInFront,
    this._now = DateTime.now,
    this._interval = const Duration(seconds: 15),
    this._limit = const Duration(minutes: 5),
  });

  /// Saves the caption of the item [assetId] with [save] and gives its answer. After a save that
  /// answers true, asks for changes at every interval until the item's combined vector is one
  /// made from an edited caption and is not the one held before the save. Asks nothing while the
  /// app is away from the front, carries on when it is back, and gives up at the limit.
  Future<bool> follow(String assetId, Future<bool> Function() save) async {
    final heldAtSave = (await _read(assetId)).vector;
    if (!await save()) {
      return false;
    }

    _waiting[assetId] = (heldAtSave: heldAtSave, until: _now().add(_limit));
    _log.info('Asking for the combined vector of the edited caption of $assetId');
    _nextAsk ??= Timer(_interval, _ask);
    return true;
  }

  /// Drops every edit it is asking for, as at a sign-out.
  void forget() {
    if (_waiting.isNotEmpty) {
      _log.info('Dropped the ${_waiting.length} edited captions it was asking for');
    }
    _clear();
  }

  /// Stops asking.
  void dispose() => _clear();

  void _clear() {
    _nextAsk?.cancel();
    _nextAsk = null;
    _isPaused = false;
    _waiting.clear();
  }

  Future<void> _ask() async {
    _giveUpPastLimit();
    if (_waiting.isNotEmpty) {
      if (_isInFront()) {
        if (_isPaused) {
          _isPaused = false;
          _log.info('Carried on asking for ${_waiting.length} edited captions: the app is back in front');
        }
        await _askForChanges();
        await _dropArrived();
        _giveUpPastLimit();
      } else if (!_isPaused) {
        _isPaused = true;
        _log.info('Paused asking for ${_waiting.length} edited captions: the app is away from the front');
      }
    }

    _nextAsk?.cancel();
    if (_waiting.isEmpty) {
      _nextAsk = null;
      _isPaused = false;
    } else {
      _nextAsk = Timer(_interval, _ask);
    }
  }

  Future<void> _dropArrived() async {
    for (final assetId in _waiting.keys.toList()) {
      final read = await _read(assetId);
      final waiting = _waiting[assetId];
      if (read.isRead && waiting != null && _isForEdit(read.vector, heldAtSave: waiting.heldAtSave)) {
        _log.info('The combined vector of the edited caption of $assetId has arrived');
        _waiting.remove(assetId);
      }
    }
  }

  void _giveUpPastLimit() {
    final now = _now();
    _waiting.removeWhere((assetId, waiting) {
      final isPast = !now.isBefore(waiting.until);
      if (isPast) {
        _log.info('Gave up asking for the combined vector of the edited caption of $assetId');
      }
      return isPast;
    });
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

typedef _Waiting = ({CombinedVector? heldAtSave, DateTime until});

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
