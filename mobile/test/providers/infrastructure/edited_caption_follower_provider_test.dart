import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/models/auth/auth_state.model.dart';
import 'package:immich_mobile/providers/app_life_cycle.provider.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/edited_caption_follower.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../../infrastructure/repository.mock.dart';
import '../../service.mocks.dart';

class _AuthNotifier extends AuthNotifier {
  _AuthNotifier(Ref ref)
    : super(
        MockAuthService(),
        MockApiService(),
        MockUserService(),
        MockSecureStorageService(),
        MockWidgetService(),
        ref,
      ) {
    setAuthenticated(true);
  }

  void setAuthenticated(bool isAuthenticated) => state = AuthState(
    deviceId: 'device-1',
    userId: 'user-1',
    userEmail: 'user@example.com',
    name: 'User',
    profileImagePath: '',
    isAdmin: false,
    isAuthenticated: isAuthenticated,
  );
}

class _LifeCycleNotifier extends AppLifeCycleNotifier {
  _LifeCycleNotifier(super.ref);

  void setState(AppLifeCycleEnum to) => state = to;
}

void main() {
  late MockBackgroundSyncManager backgroundSync;
  late ProviderContainer container;

  setUp(() {
    backgroundSync = MockBackgroundSyncManager();
    final drift = MockDrift();
    final vectorStore = MockVectorStoreRepository();
    when(() => backgroundSync.syncRemote()).thenAnswer((_) async => true);
    when(() => drift.vectorStoreRepository).thenReturn(vectorStore);
    when(() => vectorStore.get(any())).thenAnswer((_) async => null);

    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(_AuthNotifier.new),
        appStateProvider.overrideWith(_LifeCycleNotifier.new),
        backgroundSyncProvider.overrideWithValue(backgroundSync),
        driftProvider.overrideWithValue(drift),
      ],
    );
  });

  tearDown(() => container.dispose());

  test('signing out drops every edit, and signing in again asks nothing for them', () {
    fakeAsync((async) {
      final auth = container.read(authProvider.notifier) as _AuthNotifier;
      unawaited(container.read(editedCaptionFollowerProvider).follow('item', () async => true));
      async.elapse(const Duration(seconds: 15));
      verify(() => backgroundSync.syncRemote()).called(1);

      auth.setAuthenticated(false);
      auth.setAuthenticated(true);
      async.elapse(const Duration(minutes: 5));

      verifyNever(() => backgroundSync.syncRemote());
    });
  });

  test('nothing is asked while the app is paused or detached, and the asking carries on in any other state', () {
    fakeAsync((async) {
      final lifeCycle = container.read(appStateProvider.notifier) as _LifeCycleNotifier;
      unawaited(container.read(editedCaptionFollowerProvider).follow('item', () async => true));

      for (final away in [AppLifeCycleEnum.paused, AppLifeCycleEnum.detached]) {
        lifeCycle.setState(away);
        async.elapse(const Duration(seconds: 30));
        verifyNever(() => backgroundSync.syncRemote());
      }

      for (final inFront in [AppLifeCycleEnum.resumed, AppLifeCycleEnum.inactive, AppLifeCycleEnum.hidden]) {
        lifeCycle.setState(inFront);
        async.elapse(const Duration(seconds: 15));
        verify(() => backgroundSync.syncRemote()).called(1);
      }
    });
  });
}
