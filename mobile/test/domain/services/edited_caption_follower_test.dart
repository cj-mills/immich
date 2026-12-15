import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/combined_vector.model.dart';
import 'package:immich_mobile/domain/services/edited_caption_follower.dart';

const _item = 'item';
const _interval = Duration(seconds: 15);
const _limit = Duration(minutes: 5);

final _start = DateTime(2026);
late FakeAsync _time;

void _fakeTime(void Function(FakeAsync async) body) => fakeAsync((async) {
  _time = async;
  body(async);
});

CombinedVector _vector(double first, {required bool edited}) =>
    CombinedVector(vector: Float32List.fromList([first, 0.5]), edited: edited);

void main() {
  late Map<String, CombinedVector> store;
  late int asked;
  late bool isInFront;
  late Duration askTakes;
  late bool storeFails;
  late EditedCaptionFollower sut;

  setUp(() {
    store = {_item: _vector(0.1, edited: false)};
    asked = 0;
    isInFront = true;
    askTakes = Duration.zero;
    storeFails = false;
    sut = EditedCaptionFollower(
      askForChanges: () async {
        asked++;
        await Future<void>.delayed(askTakes);
        return true;
      },
      held: (assetId) async => storeFails ? throw StateError('closed') : store[assetId],
      isInFront: () => isInFront,
      now: () => _start.add(_time.elapsed),
      interval: _interval,
      limit: _limit,
    );
  });

  tearDown(() => sut.dispose());

  test('a saved caption starts the asking, and the arrival of its vector ends it', () {
    _fakeTime((async) {
      unawaited(sut.follow(_item, () async => true));
      async.elapse(_interval);
      expect(asked, 1);
      async.elapse(_interval);
      expect(asked, 2);

      store[_item] = _vector(0.2, edited: true);
      async.elapse(_interval);
      expect(asked, 3);

      async.elapse(_limit);
      expect(asked, 3);
    });
  });

  test('an edit of an edited caption is followed until the vector held at the save is replaced', () {
    _fakeTime((async) {
      store[_item] = _vector(0.1, edited: true);
      unawaited(sut.follow(_item, () async => true));
      async.elapse(_interval * 2);
      expect(asked, 2);

      store[_item] = _vector(0.2, edited: true);
      async.elapse(_limit);
      expect(asked, 3);
    });
  });

  test('a vector made from a caption that is not an edited caption does not end the asking', () {
    _fakeTime((async) {
      unawaited(sut.follow(_item, () async => true));
      store[_item] = _vector(0.2, edited: false);
      async.elapse(_interval * 2);

      expect(asked, 2);
    });
  });

  test('a save that fails starts nothing', () {
    _fakeTime((async) {
      unawaited(sut.follow(_item, () async => false));
      unawaited(expectLater(sut.follow(_item, () async => throw StateError('unreachable')), throwsStateError));
      async.elapse(_limit);

      expect(asked, 0);
    });
  });

  test('gives up at the limit when no vector arrives', () {
    _fakeTime((async) {
      unawaited(sut.follow(_item, () async => true));
      async.elapse(_limit * 3);

      expect(asked, inInclusiveRange(19, 20));
    });
  });

  test('an edit is kept while the app is away from the front, and followed to its vector after the return', () {
    _fakeTime((async) {
      unawaited(sut.follow(_item, () async => true));
      async.elapse(_interval);
      expect(asked, 1);

      isInFront = false;
      async.elapse(_interval * 3);
      isInFront = true;
      async.elapse(_interval);
      expect(asked, 2);

      store[_item] = _vector(0.2, edited: true);
      async.elapse(_interval);
      expect(asked, 3);

      async.elapse(_limit);
      expect(asked, 3);
    });
  });

  test('nothing is asked while the app is away from the front', () {
    _fakeTime((async) {
      unawaited(sut.follow(_item, () async => true));
      isInFront = false;
      async.elapse(_limit * 2);

      expect(asked, 0);
    });
  });

  test('an edit whose limit ends while the app is away is not asked for after the return', () {
    _fakeTime((async) {
      unawaited(sut.follow(_item, () async => true));
      isInFront = false;
      async.elapse(_limit + const Duration(seconds: 1));
      isInFront = true;
      async.elapse(_limit);

      expect(asked, 0);
    });
  });

  test('the limit runs from the save, not from the return to the front', () {
    _fakeTime((async) {
      unawaited(sut.follow(_item, () async => true));
      isInFront = false;
      async.elapse(const Duration(minutes: 4));
      isInFront = true;
      async.elapse(_limit);

      expect(asked, 3);
    });
  });

  test('forgetting drops every edit, and nothing is asked for them afterwards', () {
    _fakeTime((async) {
      const other = 'other';
      unawaited(sut.follow(_item, () async => true));
      unawaited(sut.follow(other, () async => true));
      async.elapse(_interval);
      expect(asked, 1);

      sut.forget();
      async.elapse(_limit);
      expect(asked, 1);
    });
  });

  test('each item is followed until its own vector arrives', () {
    _fakeTime((async) {
      const other = 'other';
      unawaited(sut.follow(_item, () async => true));
      unawaited(sut.follow(other, () async => true));
      async.elapse(_interval);
      store[_item] = _vector(0.2, edited: true);
      async.elapse(_interval * 2);
      expect(asked, 3);

      store[other] = _vector(0.3, edited: true);
      async.elapse(_limit);
      expect(asked, 4);
    });
  });

  test('gives up at the limit however long each ask takes', () {
    _fakeTime((async) {
      askTakes = const Duration(seconds: 45);
      unawaited(sut.follow(_item, () async => true));
      async.elapse(_limit * 3);

      expect(asked, 5);
    });
  });

  test('a caption is saved, and followed, when the store cannot be read before the save', () {
    _fakeTime((async) {
      storeFails = true;
      var saved = false;
      unawaited(sut.follow(_item, () async => saved = true));
      async.flushMicrotasks();
      storeFails = false;
      expect(saved, isTrue);

      store[_item] = _vector(0.1, edited: true);
      async.elapse(_limit);
      expect(asked, 1);
    });
  });

  test('a later edit is followed after the store could not be read during an ask', () {
    _fakeTime((async) {
      unawaited(sut.follow(_item, () async => true));
      storeFails = true;
      async.elapse(_limit * 2);
      storeFails = false;
      final askedBefore = asked;

      unawaited(sut.follow(_item, () async => true));
      async.elapse(_interval);
      expect(asked, askedBefore + 1);
    });
  });
}
