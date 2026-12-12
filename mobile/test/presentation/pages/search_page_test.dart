import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/platform/remote_image_api.g.dart';
import 'package:immich_mobile/presentation/pages/search/paginated_search.provider.dart';
import 'package:immich_mobile/presentation/pages/search/search.page.dart';
import 'package:immich_mobile/providers/server_info.provider.dart';

import '../../unit/presentation/presentation_context.dart';

/// Server info whose features arrive after the page is built, like on a slow or late connection
class DelayedServerInfoNotifier extends ServerInfoNotifier {
  DelayedServerInfoNotifier(super.serverInfoService);

  void enableSmartSearch() => state = state.copyWith(serverFeatures: state.serverFeatures.copyWith(smartSearch: true));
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
}
