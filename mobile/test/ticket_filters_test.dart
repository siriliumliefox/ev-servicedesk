import 'package:ev_servicedesk/app/app_state.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/screens/support/support_screen.dart';
import 'package:ev_servicedesk/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _TicketsRepo extends PrototypeRepository {
  _TicketsRepo(this.items, this.cars) : super(latency: Duration.zero);

  final List<Ticket> items;
  final List<Vehicle> cars;

  @override
  Future<List<Vehicle>> vehicles() async => cars;

  @override
  Future<List<NotificationItem>> notifications() async => const [];

  @override
  Future<List<Ticket>> tickets() async => items;
}

Ticket _ticket(int id, TicketStatus status, {int vehicleId = 101}) => Ticket(
      id: id,
      vehicleId: vehicleId,
      category: TicketCategory.audio,
      status: status,
      summary: 'Описание $id',
      createdAt: DateTime(2026, 12, 21),
    );

Finder _filter(String id) => find.byKey(Key('ticket-filter-$id'));
Finder _row(int id) => find.byKey(Key('ticket-$id'));

Future<void> _openTickets(WidgetTester tester, List<Ticket> items, {List<Vehicle> cars = const []}) async {
  tester.view.physicalSize = const Size(320, 852);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final state = AppState(_TicketsRepo(items, cars), signedIn: true);
  addTearDown(state.dispose);
  await state.refresh();
  await tester.pumpWidget(AppScope(
    state: state,
    child: MaterialApp(theme: evTheme(Brightness.light), home: const SupportScreen()),
  ));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Обращения'));
  await tester.pumpAndSettle();
}

Future<void> _select(WidgetTester tester, String id) async {
  await tester.tap(_filter(id));
  await tester.pumpAndSettle();
  expect(tester.widget<ChoiceChip>(_filter(id)).selected, isTrue);
}

void main() {
  testWidgets('обращения: фильтры считают статусы и сохраняют порядок списка', (tester) async {
    await _openTickets(tester, [
      _ticket(1042, TicketStatus.inProgress),
      _ticket(10, TicketStatus.resolved),
      _ticket(20, TicketStatus.waitingVendor),
      _ticket(30, TicketStatus.newTicket),
    ]);

    expect(tester.widget<ChoiceChip>(_filter('all')).selected, isTrue);
    expect(find.text('Все · 4'), findsOneWidget);
    expect(find.text('Активные · 3'), findsOneWidget);
    expect(find.text('Решённые · 1'), findsOneWidget);
    expect(_row(10), findsOneWidget);
    await _select(tester, 'active');
    expect(_row(10), findsNothing);
    expect(_row(30), findsOneWidget);
    expect(tester.getTopLeft(_row(1042)).dy, lessThan(tester.getTopLeft(_row(20)).dy));

    await tester.tap(_row(1042));
    await tester.pumpAndSettle();
    expect(find.text('Обращение №1042'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(_filter('active')).selected, isTrue);
    expect(_row(10), findsNothing);

    await _select(tester, 'resolved');
    expect(_row(10), findsOneWidget);
    expect(_row(1042), findsNothing);
    await _select(tester, 'all');
    expect(_row(1042), findsOneWidget);
    expect(_row(10), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('обращения: пустой результат не скрывает фильтры', (tester) async {
    await _openTickets(tester, [_ticket(1042, TicketStatus.inProgress)]);
    await _select(tester, 'resolved');
    expect(find.text('Решённых обращений нет'), findsOneWidget);
    expect(_row(1042), findsNothing);
    expect(find.byType(RefreshIndicator), findsOneWidget);
    await _select(tester, 'all');
    expect(_row(1042), findsOneWidget);
  });
  testWidgets('обращения: модель и маска соответствуют авто заявки, а не выбранному авто', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const model = VehicleModel(id: 1, brand: 'Zeekr', model: '001');
    const first = Vehicle(id: 101, vin: 'TESTVEHICLE0001234', mileage: 10, vehicleModel: model);
    const second = Vehicle(id: 102, vin: 'TESTVEHICLE0009876', mileage: 20, vehicleModel: model);
    await _openTickets(tester, [
      _ticket(1042, TicketStatus.inProgress, vehicleId: second.id),
      _ticket(10, TicketStatus.resolved, vehicleId: first.id),
      _ticket(20, TicketStatus.newTicket, vehicleId: 999),
    ], cars: const [first, second]);

    Finder car(int id, String label) => find.descendant(of: _row(id), matching: find.text(label));
    expect(car(1042, 'Zeekr 001 · •••• 9876'), findsOneWidget);
    expect(car(10, 'Zeekr 001 · •••• 1234'), findsOneWidget);
    expect(car(20, 'Авто недоступно'), findsOneWidget);
    expect(find.textContaining(first.vin), findsNothing);
    expect(find.textContaining(second.vin), findsNothing);
    await _select(tester, 'active');
    expect(_row(10), findsNothing);
    await tester.tap(_row(1042));
    await tester.pumpAndSettle();
    expect(find.text('Обращение №1042'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

}
