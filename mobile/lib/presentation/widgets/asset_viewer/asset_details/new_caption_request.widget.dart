import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/action.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset_viewer/asset.provider.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';

/// Under an edited caption, the button that asks the workstation for a new caption for the item
/// [assetId], and in its place, once asked, a line saying the caption is on its way. Under any
/// other caption, nothing.
class NewCaptionRequest extends ConsumerWidget {
  final String assetId;

  const NewCaptionRequest({super.key, required this.assetId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mark = ref.watch(captionMarkProvider(assetId)).valueOrNull;
    if (mark == null || !mark.edited) {
      return const SizedBox.shrink();
    }

    if (mark.newCaptionRequested) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          context.t.new_caption_requested,
          style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceSecondary),
        ),
      );
    }

    return TextButton(
      style: TextButton.styleFrom(padding: EdgeInsets.zero, alignment: Alignment.centerLeft),
      onPressed: () async {
        final request = await ref.read(actionProvider.notifier).requestNewCaption(ActionSource.viewer);
        if (!request.success && context.mounted) {
          ImmichToast.show(context: context, msg: context.t.scaffold_body_error_occurred, toastType: ToastType.error);
        }
      },
      child: Text(context.t.new_caption_request),
    );
  }
}
