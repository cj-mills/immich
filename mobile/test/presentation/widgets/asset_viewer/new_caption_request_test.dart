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
  final other = RemoteAssetFactory.create();
  late MockActionService actionService;
  late StreamController<CaptionMark?> marks;

  setUp(() {
    actionService = MockActionService();
    marks = StreamController<CaptionMark?>();
  });

  tearDown(() {
    unawaited(marks.close());
  });

  Future<void> pump(WidgetTester tester, CaptionMark? mark, {ValueNotifier<String>? shown}) async {
    late WidgetRef ref;
    final shownItem = shown ?? ValueNotifier(item.id);
    addTearDown(shownItem.dispose);
    final assetService = MockAssetService();
    when(() => assetService.watchAsset(item)).thenAnswer((_) => const Stream.empty());
    marks.add(mark);
    await tester.pumpConsumerWidget(
      Consumer(
        builder: (context, widgetRef, _) {
          ref = widgetRef;
          return ValueListenableBuilder(
            valueListenable: shownItem,
            builder: (_, id, _) => NewCaptionRequest(assetId: id),
          );
        },
      ),
      overrides: [
        actionServiceProvider.overrideWithValue(actionService),
        assetServiceProvider.overrideWithValue(assetService),
        foregroundUploadServiceProvider.overrideWithValue(MockForegroundUploadService()),
        captionMarkProvider(item.id).overrideWith((ref) => marks.stream),
        captionMarkProvider(other.id).overrideWith((ref) => Stream.value((edited: true, newCaptionRequested: false))),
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

  testWidgets('shows it is working, and sends nothing on a second tap, while the request is on its way', (
    tester,
  ) async {
    final answer = Completer<void>();
    when(() => actionService.requestNewCaption(item.id)).thenAnswer((_) => answer.future);
    await pump(tester, (edited: true, newCaptionRequested: false));

    await tester.tap(find.text(_button));
    await tester.pump();
    await tester.tap(find.text(_button));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    verify(() => actionService.requestNewCaption(item.id)).called(1);

    answer.complete();
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('shows one error and brings the button back when a request tapped several times fails', (tester) async {
    final answer = Completer<void>();
    when(() => actionService.requestNewCaption(item.id)).thenAnswer((_) => answer.future);
    await pump(tester, (edited: true, newCaptionRequested: false));

    await tester.tap(find.text(_button));
    await tester.pump();
    await tester.tap(find.text(_button));
    await tester.tap(find.text(_button));
    answer.completeError(Exception('unreachable'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Error occurred'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.tap(find.text(_button));
    await tester.pump();
    verify(() => actionService.requestNewCaption(item.id)).called(2);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('sends one request for taps that land before the button has shown it is working', (tester) async {
    final answer = Completer<void>();
    when(() => actionService.requestNewCaption(item.id)).thenAnswer((_) => answer.future);
    await pump(tester, (edited: true, newCaptionRequested: false));

    await tester.tap(find.text(_button));
    await tester.tap(find.text(_button));
    await tester.pump();

    verify(() => actionService.requestNewCaption(item.id)).called(1);
    answer.complete();
    await tester.pump();
  });

  testWidgets('does not show another item as working while a request is on its way', (tester) async {
    final answer = Completer<void>();
    final shown = ValueNotifier(item.id);
    when(() => actionService.requestNewCaption(item.id)).thenAnswer((_) => answer.future);
    await pump(tester, (edited: true, newCaptionRequested: false), shown: shown);

    await tester.tap(find.text(_button));
    await tester.pump();
    shown.value = other.id;
    await tester.pump();
    await tester.pump();

    expect(find.text(_button), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    answer.complete();
    await tester.pump();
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
