import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/edited_caption_follower.dart';
import 'package:immich_mobile/providers/app_life_cycle.provider.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';

final editedCaptionFollowerProvider = Provider<EditedCaptionFollower>((ref) {
  final follower = EditedCaptionFollower(
    askForChanges: () => ref.read(backgroundSyncProvider).syncRemote(),
    held: (assetId) => ref.read(driftProvider).vectorStoreRepository.get(assetId),
    isInFront: () {
      final appState = ref.read(appStateProvider);
      return appState != AppLifeCycleEnum.paused && appState != AppLifeCycleEnum.detached;
    },
  );
  ref.listen(authProvider.select((auth) => auth.isAuthenticated), (_, isAuthenticated) {
    if (!isAuthenticated) {
      follower.forget();
    }
  });
  ref.onDispose(follower.dispose);
  return follower;
});
