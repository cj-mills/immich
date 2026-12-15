import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/data/server/person.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/presentation/widgets/people/person_edit_birthday_modal.widget.dart';
import 'package:immich_mobile/presentation/widgets/people/person_edit_name_modal.widget.dart';
import 'package:mocktail/mocktail.dart';
import 'package:openapi/api.dart';

import '../../../widget_tester_extensions.dart';

class _MockPersonApiRepository extends Mock implements PersonApiRepository {}

const _unreachableMessage = "Can't reach home right now";
const _stockMessage = 'Error occurred';

final _unreachable = ApiException.withInner(
  HttpStatus.badRequest,
  'HTTP connection failed: PUT /people/id',
  http.ClientException('Failed to connect'),
  StackTrace.empty,
);
final _answeredWithAnError = ApiException(HttpStatus.internalServerError, '{"message":"Internal server error"}');

void main() {
  late _MockPersonApiRepository api;

  setUp(() {
    api = _MockPersonApiRepository();
  });

  Future<void> saveName(WidgetTester tester, Person person, String name, Object error) async {
    when(() => api.update(person.id, name: name)).thenThrow(error);
    await tester.pumpConsumerWidget(
      PersonNameEditForm(person: person),
      overrides: [personApiRepositoryProvider.overrideWithValue(api)],
    );

    await tester.enterText(find.byType(TextFormField), name);
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> saveBirthday(WidgetTester tester, Person person, Object error) async {
    when(() => api.update(person.id, birthday: any(named: 'birthday'))).thenThrow(error);
    await tester.pumpConsumerWidget(
      PersonBirthdayEditForm(person: person),
      overrides: [personApiRepositoryProvider.overrideWithValue(api)],
    );

    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> expectShown(WidgetTester tester, String message) async {
    expect(find.text(message), findsOneWidget);
    expect(find.text(message == _stockMessage ? _unreachableMessage : _stockMessage), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  }

  group('with the workstation unreachable, says it cannot reach home when', () {
    testWidgets('a face group is named', (tester) async {
      await saveName(tester, const Person(id: 'face-group', name: ''), 'Ada Lovelace', _unreachable);

      await expectShown(tester, _unreachableMessage);
    });

    testWidgets('a person is renamed', (tester) async {
      await saveName(tester, const Person(id: 'ada', name: 'Ada'), 'Ada Lovelace', _unreachable);

      await expectShown(tester, _unreachableMessage);
    });

    testWidgets('a birthday is set', (tester) async {
      await saveBirthday(tester, const Person(id: 'ada', name: 'Ada Lovelace'), _unreachable);

      await expectShown(tester, _unreachableMessage);
    });
  });

  group('when the workstation answers with an error, shows the stock error when', () {
    testWidgets('a person is renamed', (tester) async {
      await saveName(tester, const Person(id: 'ada', name: 'Ada'), 'Ada Lovelace', _answeredWithAnError);

      await expectShown(tester, _stockMessage);
    });

    testWidgets('a birthday is set', (tester) async {
      await saveBirthday(tester, const Person(id: 'ada', name: 'Ada Lovelace'), _answeredWithAnError);

      await expectShown(tester, _stockMessage);
    });
  });
}
