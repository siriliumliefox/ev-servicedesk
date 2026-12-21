import 'package:ev_servicedesk/app/app_state.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/screens/support/support_screen.dart';
import 'package:ev_servicedesk/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _TicketsRepo extends PrototypeRepository {
  _TicketsRepo(this.items) : super(latency: Duration.zero);

  final List<Ticket> items;

  @override
  Future<List<Ticket>> tickets() async => items;
}

Ticket _ticket(int id, TicketStatus status) => Ticket(
      id: id,
      vehicleId: 101,
      category: TicketCategory.audio,
      status: status,
      summary: 'Описание $id',
      createdAt: DateTime(2026, 12, 21),
    );

Finder _filter(String id) => find.byKey(Key('ticket-filter-$id'));
Finder _row(int id) => find.byKey(Key('ticket-$id'));

Future<void> _openTickets(WidgetTester tester, List<Ticket> items) async {
  tester.view.physicalSize = const Size(320, 852);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final state = AppState(_TicketsRepo(items), signedIn: true);
  addTearDown(state.dispose);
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
}
