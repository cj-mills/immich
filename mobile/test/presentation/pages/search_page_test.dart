import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/domain/services/model_file.service.dart';
import 'package:immich_mobile/domain/services/search.service.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';
import 'package:immich_mobile/platform/remote_image_api.g.dart';
import 'package:immich_mobile/presentation/pages/search/paginated_search.provider.dart';
import 'package:immich_mobile/presentation/pages/search/search.page.dart';
import 'package:immich_mobile/providers/infrastructure/model_file.provider.dart';
import 'package:immich_mobile/providers/server_info.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../../unit/presentation/presentation_context.dart';

/// Server info whose features arrive after the page is built, like on a slow or late connection
class DelayedServerInfoNotifier extends ServerInfoNotifier {
  DelayedServerInfoNotifier(super.serverInfoService);

  void enableSmartSearch() => state = state.copyWith(serverFeatures: state.serverFeatures.copyWith(smartSearch: true));
}

class _MockSearchService extends Mock implements SearchService {}

class _ModelFile extends ModelFileNotifier {
  final ModelFileStatus _status;

  _ModelFile(this._status);

  @override
  ModelFileStatus build() => _status;
}

void main() {
  late PresentationContext context;

  setUp(() async => context = await PresentationContext.create());

  tearDown(() async => context.dispose());

  final contextSearchIcon = find.byIcon(Icons.image_search_rounded);
  final filenameSearchIcon = find.byIcon(Icons.abc_rounded);

  Future<DelayedServerInfoNotifier> pumpSearchPage(WidgetTester tester, {List<Override> overrides = const []}) async {
    final serverInfo = DelayedServerInfoNotifier(context.service.serverInfo);
    await tester.pumpTestWidget(
      context,
      const SearchPage(),
      overrides: [serverInfoProvider.overrideWith((ref) => serverInfo), ...overrides],
    );
    return serverInfo;
  }

  testWidgets('searches by description of the photo before the server has reported its features', (tester) async {
    await pumpSearchPage(tester);

    expect(contextSearchIcon, findsOneWidget);
    expect(filenameSearchIcon, findsNothing);

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();

    expect(contextSearchIcon, findsNWidgets(2));
  });

  testWidgets('keeps the search type selected by the user', (tester) async {
    final serverInfo = await pumpSearchPage(tester);

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.text_snippet_outlined));
    await tester.pumpAndSettle();

    serverInfo.enableSmartSearch();
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.text_snippet_outlined), findsOneWidget);
    expect(contextSearchIcon, findsNothing);
  });

  testWidgets('shows a row for each person the typed text names, while it is typed', (tester) async {
    const api = 'dev.flutter.pigeon.immich_mobile.RemoteImageApi';
    tester.binding.defaultBinaryMessenger
      ..setMockDecodedMessageHandler<Object?>(
        const BasicMessageChannel<Object?>('$api.requestImage', RemoteImageApi.pigeonChannelCodec),
        (_) => Completer<Object?>().future,
      )
      ..setMockDecodedMessageHandler<Object?>(
        const BasicMessageChannel<Object?>('$api.cancelRequest', RemoteImageApi.pigeonChannelCodec),
        (_) async => const <Object?>[null],
      );
    await pumpSearchPage(
      tester,
      overrides: [
        peopleNamedProvider.overrideWith(
          (ref, text) async => text == 'Ada' ? const [Person(id: 'ada', name: 'Ada')] : const [],
        ),
      ],
    );

    await tester.enterText(find.byKey(const Key('search_text_field')), 'Ada');
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ListTile, 'Ada'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('search_text_field')), 'Ada at');
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ListTile, 'Ada'), findsNothing);
  });

  testWidgets('runs a search entered again with the same text and filters', (tester) async {
    registerFallbackValue(
      const SearchFilter(
        people: {},
        location: SearchLocationFilter(),
        camera: SearchCameraFilter(),
        date: SearchDateFilter(),
        rating: SearchRatingFilter(),
        display: SearchDisplayFilters(isNotInAlbum: false, isArchive: false, isFavorite: false),
        mediaType: AssetType.other,
      ),
    );
    final searchService = _MockSearchService();
    when(() => searchService.search(any(), any())).thenAnswer((_) async => null);
    await pumpSearchPage(
      tester,
      overrides: [
        peopleNamedProvider.overrideWith((ref, text) async => const []),
        paginatedSearchProvider.overrideWith(
          (ref) => PaginatedSearchNotifier(searchService, context.repository.remoteAsset.repo),
        ),
      ],
    );

    Future<void> enter(String text) async {
      await tester.enterText(find.byKey(const Key('search_text_field')), text);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
    }

    await enter('a retirement party');
    await enter('a retirement party');

    final searched = verify(() => searchService.search(captureAny(), 1)).captured;
    expect([for (final SearchFilter filter in searched) filter.context], ['a retirement party', 'a retirement party']);
  });

  group('while the model file is not in place', () {
    Future<void> pumpWith(WidgetTester tester, ModelFileStatus status) =>
        pumpSearchPage(tester, overrides: [modelFileProvider.overrideWith(() => _ModelFile(status))]);

    testWidgets('says how much of what search needs has arrived, while it is fetched', (tester) async {
      await pumpWith(tester, const ModelFileStatus(ModelFileStep.fetching, percent: 42));

      expect(
        find.text('Search is getting ready: 42% of what it needs has arrived. You can keep using the app.'),
        findsOneWidget,
      );
    });

    testWidgets('says search is getting ready before the size of what it needs is known', (tester) async {
      await pumpWith(tester, const ModelFileStatus(ModelFileStep.fetching));

      expect(find.text('Search is getting ready. You can keep using the app.'), findsOneWidget);
    });

    testWidgets('says search will be ready once the server is reached, while it cannot be', (tester) async {
      await pumpWith(tester, const ModelFileStatus(ModelFileStep.waiting));

      expect(
        find.text(
          "Search isn't ready yet. It needs a file from your server and will fetch it by itself once it can reach the server.",
        ),
        findsOneWidget,
      );
    });

    testWidgets('says nothing once the file is in place', (tester) async {
      await pumpWith(tester, const ModelFileStatus(ModelFileStep.ready));

      expect(find.textContaining('Search is'), findsNothing);
      expect(find.textContaining("Search isn't"), findsNothing);
    });
  });
}
