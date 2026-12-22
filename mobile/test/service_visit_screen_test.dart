import 'package:ev_servicedesk/app/app_state.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/data/repository.dart';
import 'package:ev_servicedesk/data/service_visit.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:ev_servicedesk/screens/support/ticket_create_screen.dart';
import 'package:ev_servicedesk/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Page;

ServiceVisit _visit(int id, ServiceVisitState state) => ServiceVisit(
      ticketId: id,
      state: state,
      serviceTimezone: 'Europe/Minsk',
      scheduledAt: DateTime.utc(2027, 1, 10, 9),
    );

class _Repo extends PrototypeRepository {
  _Repo() : super(latency: Duration.zero);

  bool failVisits = true;
  int loads = 0;
  bool paginate = false;
  Ticket? created;
  final visits = [
    _visit(1042, ServiceVisitState.scheduled),
    _visit(201, ServiceVisitState.pending),
    _visit(202, ServiceVisitState.completed),
    _visit(203, ServiceVisitState.cancelled),
  ];

  final second = Ticket(
    id: 201,
    vehicleId: 102,
    category: TicketCategory.maintenance,
    status: TicketStatus.newTicket,
    summary: 'Запись на ТО',
    createdAt: DateTime.utc(2027, 1, 1),
  );

  @override
  Future<Ticket> createTicket(TicketDraft draft) async {
    final ticket = await super.createTicket(draft);
    created = ticket;
    return ticket;
  }

  @override
  Future<List<Ticket>> tickets() async => [...await super.tickets(), second];

  @override
  Future<Ticket> ticket(int ticketId) async {
    if (ticketId == second.id) return second;
    if (ticketId == 202 || ticketId == 203) throw const ApiException('NOT_FOUND', 'Нет обращения');
    return super.ticket(ticketId);
  }

  @override
  Future<Page<ServiceVisit>> serviceVisits({int page = 1}) async {
    loads++;
    if (failVisits) throw const OfflineException();
    if (paginate) {
      return Page(
        items: page == 1 ? [_visit(201, ServiceVisitState.pending)] : [
          _visit(201, ServiceVisitState.cancelled),
          _visit(202, ServiceVisitState.completed),
        ],
        page: page,
        totalPages: 2,
      );
    }
    return Page(items: visits, page: page, totalPages: 1);
  }

  @override
  Future<ServiceVisit?> serviceVisit(int ticketId) async => visits.where((v) => v.ticketId == ticketId).firstOrNull;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  test('визит: UTC преобразуется в местное время сервиса; ожидание и отмена скрывают дату', () {
    final date = _visit(1, ServiceVisitState.scheduled).confirmedMinskTime;
    expect(date, DateTime.utc(2027, 1, 10, 12));
    expect(_visit(1, ServiceVisitState.pending).confirmedMinskTime, isNull);
    expect(_visit(1, ServiceVisitState.cancelled).confirmedMinskTime, isNull);
    expect(_visit(1, ServiceVisitState.unknown).confirmedMinskTime, isNull);
    ServiceVisit parse(String time) => ServiceVisit.fromJson({
          'ticket_id': 1,
          'state': 'scheduled',
          'service_timezone': 'Europe/Minsk',
          'scheduled_start_at': time,
        });
    expect(parse('2027-01-10T23:15:00Z').confirmedMinskTime, DateTime.utc(2027, 1, 11, 2, 15));
    expect(parse('2027-01-10T23:15:00').confirmedMinskTime, isNull);
  });

  testWidgets('гараж: визиты, повтор после ошибки, реальное время и возврат на 320 px', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final repo = _Repo();
    await tester.pumpWidget(EvServiceDeskApp(repository: repo, signedIn: true));
    await tester.pumpAndSettle();
    await _tap(tester, find.byKey(const Key('open-service-visits')));
    expect(find.text('Повторить'), findsOneWidget);
    repo.failVisits = false;
    await _tap(tester, find.text('Повторить'));
    expect(find.text('Предстоящие и текущие'), findsOneWidget);
    expect(find.text('История'), findsOneWidget);
    expect(find.textContaining('Отменён'), findsWidgets);
    await _tap(tester, find.byKey(const Key('service-visit-1042')));
    expect(find.textContaining('12:00 (Минск)'), findsOneWidget);
    expect(find.byKey(const Key('visit-open-ticket')), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _tap(tester, find.byKey(const Key('service-visit-201')));
    expect(find.textContaining('Zeekr 001 ·'), findsOneWidget);
    expect(find.text('Дата и время ещё не согласованы.'), findsOneWidget);
    expect(find.byKey(const Key('visit-confirmed-time')), findsNothing);
    expect(repo.loads, greaterThan(1));
    expect(tester.takeException(), isNull);
  });
  testWidgets('чат: визит к непрофильному тикету и отсутствие карточки у старого', (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _Repo();
    final planned = repo.visits.removeAt(0);
    await tester.pumpWidget(EvServiceDeskApp(repository: repo, signedIn: true));
    await tester.pumpAndSettle();
    await _tap(tester, find.descendant(of: find.byType(NavigationBar), matching: find.text('Поддержка')));
    await _tap(tester, find.text('Обращения'));
    await _tap(tester, find.byKey(const Key('ticket-1042')));
    final card = find.byKey(const Key('open-ticket-service-visit'));
    expect(card, findsNothing);
    repo.visits.add(planned);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    await _tap(tester, card);
    expect(find.byKey(const Key('visit-confirmed-time')), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _tap(tester, find.byKey(const Key('ticket-1017')));
    expect(find.text('Обращение №1017'), findsOneWidget);
    expect(card, findsNothing);
  });
  testWidgets('визиты: не дублирует запись при изменении границы страниц', (tester) async {
    final repo = _Repo()
      ..paginate = true
      ..failVisits = false;
    await tester.pumpWidget(EvServiceDeskApp(repository: repo, signedIn: true));
    await tester.pumpAndSettle();
    await _tap(tester, find.byKey(const Key('open-service-visits')));
    expect(find.text('Предстоящие и текущие'), findsOneWidget);
    await _tap(tester, find.text('Показать ещё'));
    expect(find.text('Предстоящие и текущие'), findsNothing);
    expect(find.byKey(const Key('service-visit-201')), findsOneWidget);
    expect(find.text('История'), findsOneWidget);
    expect(find.textContaining('Авто недоступно'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('service-visit-202')));
    expect(find.text('Авто недоступно'), findsOneWidget);
    expect(find.byKey(const Key('visit-open-ticket')), findsNothing);
  });
  testWidgets('заявка: обещание согласовать время уходит после подтверждения или отмены', (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _Repo();
    final app = AppState(repo, signedIn: true);
    addTearDown(app.dispose);
    await tester.runAsync(app.refresh);
    await tester.pumpWidget(AppScope(
      state: app,
      child: MaterialApp(
        theme: evTheme(Brightness.light),
        home: const TicketCreateScreen(
          vehicleId: 101,
          booking: ServiceBooking.maintenance,
          description: 'Плановое ТО',
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final submit = find.byKey(const Key('submit-ticket'));
    final formList = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(submit, 200, scrollable: formList);
    await _tap(tester, submit);
    final id = repo.created!.id;
    final notice = find.byKey(const Key('chat-notice'));
    final visit = find.byKey(const Key('open-ticket-service-visit'));
    expect(notice, findsOneWidget);
    expect(visit, findsNothing);

    Future<void> changeVisit(ServiceVisitState state) async {
      repo.visits.removeWhere((item) => item.ticketId == id);
      repo.visits.add(_visit(id, state));
      for (final lifecycle in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(lifecycle);
      }
      await tester.pumpAndSettle();
    }

    await changeVisit(ServiceVisitState.pending);
    expect(notice, findsOneWidget);
    expect(visit, findsOneWidget);
    for (final state in [
      ServiceVisitState.scheduled,
      ServiceVisitState.readyForPickup,
      ServiceVisitState.cancelled,
    ]) {
      await changeVisit(state);
      expect(notice, findsNothing, reason: state.name);
      expect(visit, findsOneWidget);
    }
    await _tap(tester, visit);
    expect(find.text('Отменён'), findsOneWidget);
    expect(find.byKey(const Key('visit-confirmed-time')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
