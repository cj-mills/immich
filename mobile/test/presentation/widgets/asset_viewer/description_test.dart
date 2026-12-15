import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_details/description.widget.dart';
import 'package:immich_mobile/providers/infrastructure/asset_viewer/asset.provider.dart';
import 'package:immich_mobile/services/action.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../../unit/factories/remote_asset_factory.dart';
import '../../../unit/presentation/presentation_context.dart';

class _MockActionService extends Mock implements ActionService {}

void main() {
  late PresentationContext context;

  setUp(() async => context = await PresentationContext.create());

  tearDown(() async => context.dispose());

  testWidgets('an item with no caption, tapped and left as it was, is not saved', (tester) async {
    final actionService = _MockActionService();
    final item = RemoteAssetFactory.create(ownerId: context.currentUser.id);
    await tester.pumpTestWidget(
      context,
      Column(
        children: [
          SheetAssetDescription(asset: item),
          const SizedBox(height: 200, child: Text('elsewhere')),
        ],
      ),
      overrides: [
        actionServiceProvider.overrideWithValue(actionService),
        captionMarkProvider(item.id).overrideWith((ref) => Stream.value(null)),
      ],
    );

    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.tap(find.text('elsewhere'));
    await tester.pumpAndSettle();

    verifyNever(() => actionService.updateDescription(any(), any()));
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus, isFalse);
  });
}
