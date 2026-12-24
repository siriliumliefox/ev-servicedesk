import 'dart:async';

import 'package:ev_servicedesk/app/app_state.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:ev_servicedesk/screens/support/ticket_create_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Repo extends PrototypeRepository {
  _Repo({this.extraSameModel = false}) : super(latency: Duration.zero);

  final bool extraSameModel;
  bool removeSource = false;
  TicketDraft? sent;

  @override
  Future<List<Vehicle>> vehicles() async {
    final original = await super.vehicles();
    final source = original.firstWhere((v) => v.id == 101);
    return [
      for (final vehicle in original)
        if (!removeSource || vehicle.id != source.id) vehicle,
      if (extraSameModel)
        Vehicle(
          id: 103,
          vin: 'LLXAB3CF7SA067891',
          mileage: 10000,
          vehicleModel: source.vehicleModel,
        ),
    ];
  }

  @override
  Future<Ticket> createTicket(TicketDraft draft) {
    sent = draft;
    return super.createTicket(draft);
  }
}

Finder _vehicle(int id) => find.byKey(Key('vehicle-$id'));
Finder get _submit => find.byKey(const Key('submit-ticket'));

Future<void> _pump(WidgetTester tester, _Repo repo) async {
  tester.view.physicalSize = const Size(320, 900);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(EvServiceDeskApp(repository: repo, signedIn: true));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _submitForm(WidgetTester tester) async {
  final list = find.descendant(
    of: find.byType(TicketCreateScreen),
    matching: find.byType(Scrollable),
  ).first;
  await tester.scrollUntilVisible(_submit, 160, scrollable: list);
  await _tap(tester, _submit);
}

Future<void> _openFirmware(WidgetTester tester) async {
  await _tap(tester, find.byKey(const Key('notification-bell')).first);
  await _tap(tester, find.byKey(const Key('notification-1')));
  await _tap(tester, find.byKey(const Key('book-firmware')));
}

void main() {
  testWidgets('запись из гаража относится только к исходному автомобилю', (tester) async {
    final repo = _Repo();
    await _pump(tester, repo);
    await _tap(tester, find.byKey(const Key('open-priority-maintenance')));
    final book = find.byKey(const Key('book-service'));
    await tester.scrollUntilVisible(book, 160, scrollable: find.descendant(
      of: find.byType(BottomSheet), matching: find.byType(Scrollable),
    ).first);
    await _tap(tester, book);
    expect(tester.widget<ChoiceChip>(_vehicle(101)).selected, isTrue);
    expect(_vehicle(102), findsNothing);
    final description = tester.widget<TextField>(find.byKey(const Key('description'))).controller!.text;
    await _submitForm(tester);
    expect(repo.sent?.vehicleId, 101);
    expect(repo.sent?.description, description);
  });

  testWidgets('запись на прошивку позволяет выбрать только машины модели уведомления', (tester) async {
    final repo = _Repo(extraSameModel: true);
    await _pump(tester, repo);
    await _openFirmware(tester);
    expect(_vehicle(101), findsOneWidget);
    expect(_vehicle(103), findsOneWidget);
    expect(_vehicle(102), findsNothing);
    expect(tester.widget<ChoiceChip>(_vehicle(101)).selected, isFalse);
    await _tap(tester, _vehicle(101));
    await _submitForm(tester);
    expect(repo.sent?.vehicleId, 101);
  });

  testWidgets('исчезнувшее авто не подменяется другим и обычная заявка сохраняет выбор', (tester) async {
    final repo = _Repo();
    await _pump(tester, repo);
    await _openFirmware(tester);
    expect(tester.widget<ChoiceChip>(_vehicle(101)).selected, isTrue);
    expect(_vehicle(102), findsNothing);
    final app = AppScope.read(tester.element(find.byType(TicketCreateScreen)));
    repo.removeSource = true;
    unawaited(app.refresh());
    await tester.pumpAndSettle();
    expect(find.text('Автомобиль для записи недоступен'), findsOneWidget);
    final list = find.descendant(of: find.byType(TicketCreateScreen), matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(_submit, 160, scrollable: list);
    expect(tester.widget<FilledButton>(_submit).onPressed, isNull);
    expect(repo.sent, isNull);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    repo.removeSource = false;
    unawaited(app.refresh());
    await tester.pumpAndSettle();
    await _tap(tester, find.descendant(of: find.byType(NavigationBar), matching: find.text('Поддержка')));
    await _tap(tester, find.byKey(const Key('new-ticket')));
    expect(_vehicle(101), findsOneWidget);
    expect(_vehicle(102), findsOneWidget);
    await _tap(tester, _vehicle(102));
    expect(tester.widget<ChoiceChip>(_vehicle(102)).selected, isTrue);
  });
}
