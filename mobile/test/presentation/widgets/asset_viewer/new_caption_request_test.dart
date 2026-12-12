import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/combined_vector.model.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_details/new_caption_request.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset_viewer/asset.provider.dart';
import 'package:immich_mobile/services/action.service.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../../service.mocks.dart';
import '../../../unit/factories/remote_asset_factory.dart';
import '../../../widget_tester_extensions.dart';

class MockActionService extends Mock implements ActionService {}

const _button = 'Ask for a new caption';
const _message = 'A new caption is on its way';

void main() {
  final item = RemoteAssetFactory.create();
  late MockActionService actionService;
  late StreamController<CaptionMark?> marks;

  setUp(() {
    actionService = MockActionService();
    marks = StreamController<CaptionMark?>();
  });

  tearDown(() {
    unawaited(marks.close());
  });

  Future<void> pump(WidgetTester tester, CaptionMark? mark) async {
    late WidgetRef ref;
    final assetService = MockAssetService();
    when(() => assetService.watchAsset(item)).thenAnswer((_) => const Stream.empty());
    marks.add(mark);
    await tester.pumpConsumerWidget(
      Consumer(
        builder: (context, widgetRef, _) {
          ref = widgetRef;
          return NewCaptionRequest(assetId: item.id);
        },
      ),
      overrides: [
        actionServiceProvider.overrideWithValue(actionService),
        assetServiceProvider.overrideWithValue(assetService),
        foregroundUploadServiceProvider.overrideWithValue(MockForegroundUploadService()),
        captionMarkProvider(item.id).overrideWith((ref) => marks.stream),
      ],
    );
    ref.read(assetViewerProvider.notifier).setAsset(item);
    await tester.pump();
  }

  testWidgets('shows the button under an edited caption', (tester) async {
    await pump(tester, (edited: true, newCaptionRequested: false));

    expect(find.text(_button), findsOneWidget);
    expect(find.text(_message), findsNothing);
  });

  testWidgets('shows nothing under a pipeline caption', (tester) async {
    await pump(tester, (edited: false, newCaptionRequested: false));

    expect(find.text(_button), findsNothing);
    expect(find.text(_message), findsNothing);
  });

  testWidgets('shows nothing for an item the store holds no vector for', (tester) async {
    await pump(tester, null);

    expect(find.text(_button), findsNothing);
    expect(find.text(_message), findsNothing);
  });

  testWidgets('a tap asks for a new caption for the item, with no dialog', (tester) async {
    when(() => actionService.requestNewCaption(item.id)).thenAnswer((_) async {});
    await pump(tester, (edited: true, newCaptionRequested: false));

    await tester.tap(find.text(_button));
    await tester.pumpAndSettle();

    verify(() => actionService.requestNewCaption(item.id)).called(1);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('shows the message in place of the button once a new caption is requested', (tester) async {
    await pump(tester, (edited: true, newCaptionRequested: true));

    expect(find.text(_message), findsOneWidget);
    expect(find.text(_button), findsNothing);
  });

  testWidgets('shows an error and keeps the button when the workstation cannot be asked', (tester) async {
    when(() => actionService.requestNewCaption(item.id)).thenThrow(Exception('unreachable'));
    await pump(tester, (edited: true, newCaptionRequested: false));

    await tester.tap(find.text(_button));
    await tester.pump();

    expect(find.text('Error occurred'), findsOneWidget);
    expect(find.text(_button), findsOneWidget);
    expect(find.text(_message), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });
}
