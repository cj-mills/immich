import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/models/combined_vector.model.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_details/new_caption_request.widget.dart';
import 'package:immich_mobile/providers/infrastructure/asset_viewer/asset.provider.dart';
import 'package:immich_mobile/services/action.service.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:openapi/api.dart';

import '../../../unit/factories/remote_asset_factory.dart';
import '../../../widget_tester_extensions.dart';

class MockActionService extends Mock implements ActionService {}

const _button = 'Ask for a new caption';
const _message = 'A new caption is on its way';
const _unreachableMessage = "Can't reach home right now";

final _unreachable = ApiException.withInner(
  HttpStatus.badRequest,
  'HTTP connection failed: PUT /assets/metadata',
  http.ClientException('Failed to connect'),
  StackTrace.empty,
);

void main() {
  final item = RemoteAssetFactory.create();
  final other = RemoteAssetFactory.create();
  late MockActionService actionService;

  setUp(() {
    actionService = MockActionService();
  });

  Future<void> pump(WidgetTester tester, CaptionMark? mark, {ValueNotifier<String?>? shown}) async {
    final shownItem = shown ?? ValueNotifier(item.id);
    addTearDown(shownItem.dispose);
    await tester.pumpConsumerWidget(
      ScaffoldMessenger(
        key: scaffoldMessengerKey,
        child: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: shownItem,
            builder: (_, id, _) => id == null ? const SizedBox.shrink() : NewCaptionRequest(assetId: id),
          ),
        ),
      ),
      overrides: [
        actionServiceProvider.overrideWithValue(actionService),
        captionMarkProvider(item.id).overrideWith((ref) => Stream.value(mark)),
        captionMarkProvider(other.id).overrideWith((ref) => Stream.value((edited: true, newCaptionRequested: false))),
      ],
    );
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
    answer.completeError(Exception('failed'));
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
    final shown = ValueNotifier<String?>(item.id);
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

  testWidgets('still shows it is working, and sends nothing on a tap, when the details are closed and opened', (
    tester,
  ) async {
    final answer = Completer<void>();
    final shown = ValueNotifier<String?>(item.id);
    when(() => actionService.requestNewCaption(item.id)).thenAnswer((_) => answer.future);
    await pump(tester, (edited: true, newCaptionRequested: false), shown: shown);

    await tester.tap(find.text(_button));
    await tester.pump();
    shown.value = null;
    await tester.pump();
    expect(find.text(_button), findsNothing);
    shown.value = item.id;
    await tester.pump();
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.text(_button));
    await tester.pump();
    verify(() => actionService.requestNewCaption(item.id)).called(1);

    answer.complete();
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('shows each of two items as working while both requests are on their way', (tester) async {
    final answer = Completer<void>();
    final otherAnswer = Completer<void>();
    final shown = ValueNotifier<String?>(item.id);
    when(() => actionService.requestNewCaption(item.id)).thenAnswer((_) => answer.future);
    when(() => actionService.requestNewCaption(other.id)).thenAnswer((_) => otherAnswer.future);
    await pump(tester, (edited: true, newCaptionRequested: false), shown: shown);

    await tester.tap(find.text(_button));
    await tester.pump();
    shown.value = other.id;
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text(_button));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    shown.value = item.id;
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.text(_button));
    await tester.pump();

    verify(() => actionService.requestNewCaption(item.id)).called(1);
    verify(() => actionService.requestNewCaption(other.id)).called(1);

    otherAnswer.complete();
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    answer.complete();
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('shows one error when a request fails after the details are closed', (tester) async {
    final answer = Completer<void>();
    final shown = ValueNotifier<String?>(item.id);
    when(() => actionService.requestNewCaption(item.id)).thenAnswer((_) => answer.future);
    await pump(tester, (edited: true, newCaptionRequested: false), shown: shown);

    await tester.tap(find.text(_button));
    await tester.pump();
    shown.value = null;
    await tester.pump();
    answer.completeError(Exception('failed'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Error occurred'), findsOneWidget);

    shown.value = item.id;
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tap(find.text(_button));
    await tester.pump();
    verify(() => actionService.requestNewCaption(item.id)).called(2);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('shows the message in place of the button once a new caption is requested', (tester) async {
    await pump(tester, (edited: true, newCaptionRequested: true));

    expect(find.text(_message), findsOneWidget);
    expect(find.text(_button), findsNothing);
  });

  testWidgets('says it cannot reach home, and keeps the button, when the workstation is unreachable', (tester) async {
    when(() => actionService.requestNewCaption(item.id)).thenThrow(_unreachable);
    await pump(tester, (edited: true, newCaptionRequested: false));

    await tester.tap(find.text(_button));
    await tester.pump();

    expect(find.text(_unreachableMessage), findsOneWidget);
    expect(find.text('Error occurred'), findsNothing);
    expect(find.text(_button), findsOneWidget);
    expect(find.text(_message), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('shows the stock error, and keeps the button, when the workstation answers with an error', (
    tester,
  ) async {
    when(
      () => actionService.requestNewCaption(item.id),
    ).thenThrow(ApiException(HttpStatus.internalServerError, '{"message":"Internal server error"}'));
    await pump(tester, (edited: true, newCaptionRequested: false));

    await tester.tap(find.text(_button));
    await tester.pump();

    expect(find.text('Error occurred'), findsOneWidget);
    expect(find.text(_unreachableMessage), findsNothing);
    expect(find.text(_button), findsOneWidget);
    expect(find.text(_message), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });
}
