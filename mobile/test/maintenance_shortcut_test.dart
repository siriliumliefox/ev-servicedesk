import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:ev_servicedesk/screens/car/aggregate_sheet.dart';
import 'package:ev_servicedesk/screens/car/car_screen.dart';
import 'package:ev_servicedesk/screens/car/vehicle_card_screen.dart';
import 'package:ev_servicedesk/screens/support/ticket_create_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _priority = Key('maintenance-priority');
const _shortcut = Key('open-priority-maintenance');
const _unknown = AggregateStatusItem(
  aggregateTypeCode: 'brake_fluid', aggregateTypeName: 'Тормозная жидкость', status: AggregateStatus.unknown,
);
const _green = AggregateStatusItem(
  aggregateTypeCode: 'cabin_filter', aggregateTypeName: 'Салонный фильтр', status: AggregateStatus.green,
  percentage: 10, remainingKm: 9000,
);
const _yellow = AggregateStatusItem(
  aggregateTypeCode: 'cabin_filter', aggregateTypeName: 'Салонный фильтр', status: AggregateStatus.yellow,
  percentage: 85, remainingKm: 1000,
);
const _red = AggregateStatusItem(
  aggregateTypeCode: 'brake_fluid', aggregateTypeName: 'Тормозная жидкость', status: AggregateStatus.red,
  percentage: 105, remainingDays: -1,
);
const _laterRed = AggregateStatusItem(
  aggregateTypeCode: 'reducer_oil', aggregateTypeName: 'Масло редуктора', status: AggregateStatus.red,
  percentage: 110, remainingDays: -2,
);

class _Repo extends PrototypeRepository {
  _Repo({required this.second}) : super(latency: Duration.zero);

  final List<AggregateStatusItem> second;

  @override
  Future<List<AggregateStatusItem>> aggregateStatuses(int vehicleId) async => vehicleId == 102 ? second : [_green, _unknown];
}

Future<void> _pump(WidgetTester tester, _Repo repo, {required double width, double scale = 1}) async {
  tester.view.physicalSize = Size(width, 950);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(EvServiceDeskApp(repository: repo, signedIn: true));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('гараж: подсказка открывает нужный агрегат и запись для второго авто на 320 px', (tester) async {
    await _pump(tester, _Repo(second: [_yellow, _red, _laterRed]), width: 320, scale: 1.3);
    expect(find.byKey(_priority), findsNothing);
    await _tap(tester, find.byKey(const Key('vehicle-switcher')));
    await _tap(tester, find.descendant(of: find.byType(BottomSheet), matching: find.textContaining('Zeekr 001')));
    final priority = find.byKey(_priority);
    expect(find.descendant(of: priority, matching: find.text(_red.aggregateTypeName)), findsOneWidget);
    expect(find.descendant(of: priority, matching: find.text('Ещё требуют внимания: 2')), findsOneWidget);
    await _tap(tester, find.byKey(_shortcut));
    final sheet = tester.widget<AggregateSheet>(find.byType(AggregateSheet));
    expect(sheet.vehicle.id, 102);
    expect(sheet.status.aggregateTypeCode, _red.aggregateTypeCode);
    final book = find.byKey(const Key('book-service'));
    await tester.scrollUntilVisible(book, 160,
      scrollable: find.descendant(of: find.byType(AggregateSheet), matching: find.byType(Scrollable)).first);
    await _tap(tester, book);
    final form = tester.widget<TicketCreateScreen>(find.byType(TicketCreateScreen));
    expect(form.vehicleId, 102);
    expect(form.booking, ServiceBooking.replacement);
    expect(form.description, contains(_red.aggregateTypeName));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(_priority), findsOneWidget);
    final garageScroll = find.descendant(of: find.byType(CarScreen), matching: find.byType(Scrollable)).first;
    final summary = find.byKey(const Key('open-vehicle-card'));
    await tester.scrollUntilVisible(summary, -200, scrollable: garageScroll);
    await _tap(tester, summary);
    expect(tester.widget<VehicleCardScreen>(find.byType(VehicleCardScreen)).vehicleId, 102);
    expect(tester.takeException(), isNull);
  });

  testWidgets('гараж: только реальные статусы попадают в подсказку на широком экране', (tester) async {
    await _pump(tester, _Repo(second: [_yellow]), width: 650);
    expect(find.byKey(_priority), findsNothing);
    await _tap(tester, find.byKey(const Key('vehicle-switcher')));
    await _tap(tester, find.descendant(of: find.byType(BottomSheet), matching: find.textContaining('Zeekr 001')));
    final priority = find.byKey(_priority);
    expect(find.descendant(of: priority, matching: find.text('Скоро менять')), findsOneWidget);
    expect(find.textContaining('Ещё требуют внимания'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
