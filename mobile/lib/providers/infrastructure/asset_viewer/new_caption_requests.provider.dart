import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/services/action.service.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:logging/logging.dart';

final newCaptionRequestsProvider = NotifierProvider<NewCaptionRequests, Set<String>>(NewCaptionRequests.new);

/// The ids of the items with a request for a new caption on its way to the workstation.
class NewCaptionRequests extends Notifier<Set<String>> {
  final Logger _logger = Logger('NewCaptionRequests');

  @override
  Set<String> build() => const {};

  /// Asks the workstation for a new caption for the item [assetId], unless a request for it is
  /// already on its way, and shows an error if the workstation cannot be asked.
  Future<void> ask(String assetId) async {
    if (state.contains(assetId)) {
      return;
    }
    state = {...state, assetId};
    try {
      await ref.read(actionServiceProvider).requestNewCaption(assetId);
    } catch (error, stack) {
      _logger.severe('Failed to request a new caption for asset', error, stack);
      snackbar.error(StaticTranslations.instance.scaffold_body_error_occurred);
    } finally {
      state = {...state}..remove(assetId);
    }
  }
}
