import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/locales.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/combined_vector.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/generated/codegen_loader.g.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_page.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset_viewer/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/services/action.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../../unit/factories/remote_asset_factory.dart';
import '../../../unit/presentation/presentation_context.dart';

const _screen = Size(400, 800);
const _keyboardHeight = 300.0;
const _lineCount = 15;
const _keyboardTop = 500.0;
const _button = 'Ask for a new caption';

class _MockActionService extends Mock implements ActionService {}

class _OneItemTimelineService extends TimelineService {
  final BaseAsset asset;
  _OneItemTimelineService(this.asset)
    : super((
        assetSource: (_, _) async => [],
        bucketSource: () => Stream.value(const [Bucket(assetCount: 1)]),
        origin: TimelineOrigin.main,
      ));

  @override
  int get totalAssets => 1;
  @override
  BaseAsset? getAssetSafe(int index) => index == 0 ? asset : null;
}

class _DetailsShownNotifier extends AssetViewerStateNotifier {
  final BaseAsset asset;
  _DetailsShownNotifier(this.asset);

  @override
  AssetViewerState build() {
    super.build();
    return AssetViewerState(currentAsset: asset, showingDetails: true);
  }
}

void main() {
  late PresentationContext context;
  late _MockActionService actionService;
  final field = find.byType(EditableText);

  setUp(() async {
    context = await PresentationContext.create();
    actionService = _MockActionService();
  });

  tearDown(() async {
    await context.dispose();
  });

  Future<(BaseAsset, String)> pumpLongCaption(WidgetTester tester, {CaptionMark? mark}) async {
    tester.view.physicalSize = _screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final item = RemoteAssetFactory.create(ownerId: context.currentUser.id);
    final caption = [for (var line = 1; line <= _lineCount; line++) 'Line $line of the caption'].join('\n');
    final container = ProviderContainer(
      overrides: [
        ...context.overrides,
        actionServiceProvider.overrideWithValue(actionService),
        timelineServiceProvider.overrideWithValue(_OneItemTimelineService(item)),
        assetViewerProvider.overrideWith(() => _DetailsShownNotifier(item)),
        assetExifProvider(item).overrideWith((ref) => Stream.value(ExifInfo(description: caption))),
        captionMarkProvider(item.id).overrideWith((ref) => Stream.value(mark)),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: EasyLocalization(
          supportedLocales: locales.values.toList(),
          path: translationsPath,
          startLocale: locales.values.first,
          fallbackLocale: locales.values.first,
          saveLocale: false,
          useFallbackTranslations: true,
          assetLoader: const CodegenLoader(),
          child: Builder(
            builder: (context) => MaterialApp(
              localizationsDelegates: context.localizationDelegates,
              supportedLocales: context.supportedLocales,
              locale: context.locale,
              home: const Scaffold(resizeToAvoidBottomInset: false, body: AssetPage(index: 0, heroOffset: 0)),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    return (item, caption);
  }

  Future<void> tapLastLineAndRaiseKeyboard(WidgetTester tester) async {
    final lastLine = tester.getBottomLeft(field) + const Offset(24, -8);
    expect(lastLine.dy, inInclusiveRange(_keyboardTop, _screen.height));

    await tester.tapAt(lastLine);
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: _keyboardHeight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  testWidgets('a tap on the last line of a long caption shows the cursor above the keyboard', (tester) async {
    final (_, caption) = await pumpLongCaption(tester);

    await tapLastLineAndRaiseKeyboard(tester);

    final selection = tester.widget<EditableText>(field).controller.selection;
    expect(selection.extentOffset, greaterThan(caption.lastIndexOf('\n')));

    final editable = tester.state<EditableTextState>(field).renderEditable;
    final cursor = MatrixUtils.transformRect(
      editable.getTransformTo(null),
      editable.getLocalRectForCaret(selection.extent),
    );
    expect(cursor.bottom, lessThanOrEqualTo(_keyboardTop));
    expect(cursor.top, greaterThanOrEqualTo(0));
  });

  testWidgets('the new-caption button dragged above the keyboard asks for a new caption when tapped', (tester) async {
    final (item, _) = await pumpLongCaption(tester, mark: (edited: true, newCaptionRequested: false));
    when(() => actionService.requestNewCaption(item.id)).thenAnswer((_) async {});
    final button = find.text(_button);
    final pageEnd = tester.getBottomLeft(button).dy;

    await tapLastLineAndRaiseKeyboard(tester);
    await tester.dragFrom(tester.getCenter(field), const Offset(0, -250));
    await tester.pump(const Duration(milliseconds: 600));

    expect(tester.getBottomLeft(button).dy, lessThanOrEqualTo(_keyboardTop));
    expect(tester.getBottomLeft(button).dy, lessThan(pageEnd - _keyboardHeight / 2));

    final finger = await tester.startGesture(tester.getCenter(button));
    await tester.pump();
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump(const Duration(milliseconds: 50));
    await finger.up();
    await tester.pump(const Duration(milliseconds: 600));

    verify(() => actionService.requestNewCaption(item.id)).called(1);
  });
}
