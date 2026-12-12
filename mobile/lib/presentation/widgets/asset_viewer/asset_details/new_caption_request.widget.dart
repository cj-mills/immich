import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/asset_viewer/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset_viewer/new_caption_requests.provider.dart';

/// Under an edited caption, the button that asks the workstation for a new caption for the item
/// [assetId], and in its place, once asked, a line saying the caption is on its way. Under any
/// other caption, nothing. While a request for the item is on its way, the button shows it is
/// working and cannot be tapped, wherever it is drawn.
class NewCaptionRequest extends ConsumerWidget {
  final String assetId;

  const NewCaptionRequest({super.key, required this.assetId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asking = ref.watch(newCaptionRequestsProvider.select((asking) => asking.contains(assetId)));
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
      onPressed: asking ? null : () => ref.read(newCaptionRequestsProvider.notifier).ask(assetId),
      icon: asking ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : null,
      label: Text(context.t.new_caption_request),
    );
  }
}
