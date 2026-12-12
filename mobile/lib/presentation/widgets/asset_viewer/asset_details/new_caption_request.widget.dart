import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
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
/// other caption, nothing. From a tap until the request succeeds or fails, the button shows it is
/// working and cannot be tapped.
class NewCaptionRequest extends HookConsumerWidget {
  final String assetId;

  const NewCaptionRequest({super.key, required this.assetId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final askingFor = useState<String?>(null);
    final asking = askingFor.value == assetId;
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

    return TextButton.icon(
      style: TextButton.styleFrom(padding: EdgeInsets.zero, alignment: Alignment.centerLeft),
      onPressed: asking
          ? null
          : () async {
              if (askingFor.value == assetId) {
                return;
              }
              askingFor.value = assetId;
              var asked = false;
              try {
                asked = (await ref.read(actionProvider.notifier).requestNewCaption(ActionSource.viewer)).success;
              } finally {
                if (context.mounted && askingFor.value == assetId) {
                  askingFor.value = null;
                }
              }
              if (!asked && context.mounted) {
                ImmichToast.show(
                  context: context,
                  msg: context.t.scaffold_body_error_occurred,
                  toastType: ToastType.error,
                );
              }
            },
      icon: asking ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : null,
      label: Text(context.t.new_caption_request),
    );
  }
}
