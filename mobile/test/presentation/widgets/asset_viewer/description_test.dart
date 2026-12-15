import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/domain/services/edited_caption_follower.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_details/description.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset_viewer/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/edited_caption_follower.provider.dart';
import 'package:immich_mobile/services/action.service.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:mocktail/mocktail.dart';
import 'package:openapi/api.dart';

import '../../../unit/factories/remote_asset_factory.dart';
import '../../../unit/presentation/presentation_context.dart';
import '../../../widget_tester_extensions.dart';

class _MockActionService extends Mock implements ActionService {}

class _MockForegroundUploadService extends Mock implements ForegroundUploadService {}

const _unreachableMessage = "Can't reach home right now";
const _stockMessage = 'Error updating description';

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

  group('a caption save that fails', () {
    Future<void> saveFailingWith(WidgetTester tester, Object error) async {
      final actionService = _MockActionService();
      final item = RemoteAssetFactory.create(ownerId: context.currentUser.id);
      when(() => actionService.updateDescription(item.id, 'a new caption')).thenThrow(error);
      when(() => context.service.asset.service.watchAsset(item)).thenAnswer((_) => const Stream.empty());
      await tester.pumpConsumerWidget(
        Column(
          children: [
            SheetAssetDescription(
              asset: item,
              exifInfo: const ExifInfo(description: 'the old caption'),
            ),
            const SizedBox(height: 200, child: Text('elsewhere')),
          ],
        ),
        overrides: [
          ...context.overrides,
          actionServiceProvider.overrideWithValue(actionService),
          foregroundUploadServiceProvider.overrideWithValue(_MockForegroundUploadService()),
          editedCaptionFollowerProvider.overrideWithValue(
            EditedCaptionFollower(askForChanges: () async => true, held: (_) async => null, isInFront: () => true),
          ),
          captionMarkProvider(item.id).overrideWith((ref) => Stream.value(null)),
        ],
      );

      ProviderScope.containerOf(
        tester.element(find.byType(SheetAssetDescription)),
      ).read(assetViewerProvider.notifier).setAsset(item);

      await tester.enterText(find.byType(TextField), 'a new caption');
      await tester.tap(find.text('elsewhere'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      verify(() => actionService.updateDescription(item.id, 'a new caption')).called(1);
    }

    testWidgets('says it cannot reach home, and puts the old text back, when the workstation is unreachable', (
      tester,
    ) async {
      await saveFailingWith(
        tester,
        ApiException.withInner(
          HttpStatus.badRequest,
          'HTTP connection failed: PUT /assets/id',
          http.ClientException('Failed to connect'),
          StackTrace.empty,
        ),
      );

      expect(find.text(_unreachableMessage), findsOneWidget);
      expect(find.text(_stockMessage), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'the old caption');
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('shows the stock error, and puts the old text back, when the workstation answers with an error', (
      tester,
    ) async {
      await saveFailingWith(
        tester,
        ApiException(HttpStatus.internalServerError, '{"message":"Internal server error"}'),
      );

      expect(find.text(_stockMessage), findsOneWidget);
      expect(find.text(_unreachableMessage), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'the old caption');
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });
  });
}
