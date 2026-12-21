import 'dart:async';

import 'package:ev_servicedesk/app/app_state.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/data/ticket_live.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:ev_servicedesk/screens/support/ticket_chat_screen.dart';
import 'package:ev_servicedesk/screens/support/ticket_create_screen.dart';
import 'package:ev_servicedesk/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

TicketMessage _message(int id) => TicketMessage(
      id: id,
      fromClient: false,
      authorName: 'Инженер',
      body: 'Сообщение $id',
      createdAt: DateTime.utc(2026, 12, 21),
      attachments: const [],
    );

class _Live implements TicketLive {
  final controller = StreamController<TicketLiveEvent>.broadcast();
  @override
  final ValueNotifier<LiveState> state = ValueNotifier(LiveState.live);
  @override
  Stream<TicketLiveEvent> get events => controller.stream;
  @override
  void pause() {}
  @override
  void resume() {}
  @override
  Future<void> close() async {
    await controller.close();
    state.dispose();
  }
}

class _ChatRepo extends PrototypeRepository {
  _ChatRepo() : super(latency: Duration.zero);

  final live = _Live();
  @override
  Future<List<TicketMessage>> messages(int ticketId, {int? afterId}) async =>
      List.generate(40, (i) => _message(i + 1));
  @override
  TicketLive watchTicket(int ticketId, {required int afterId}) => live;
}

Finder get _list => find.byKey(const Key('chat-messages'));

Future<_ChatRepo> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(393, 852);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final repo = _ChatRepo();
  await tester.pumpWidget(EvServiceDeskApp(repository: repo, signedIn: true));
  await tester.pumpAndSettle();
  await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Поддержка')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Обращения'));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('ticket-1042')));
  await tester.pumpAndSettle();
  return repo;
}

ScrollPosition _position(WidgetTester tester) =>
    tester.widget<ListView>(_list).controller!.position;

void main() {
  testWidgets('чат открывается на последнем сообщении', (tester) async {
    await _open(tester);
    final position = _position(tester);
    expect(position.maxScrollExtent, greaterThan(0));
    expect(position.extentAfter, lessThanOrEqualTo(1));
    expect(find.text('Сообщение 40').hitTestable(), findsOneWidget);
  });

  testWidgets('новый ответ не сбивает чтение истории; кнопка возвращает вниз', (tester) async {
    final repo = await _open(tester);
    final position = _position(tester);
    position.jumpTo(0);
    await tester.pumpAndSettle();
    repo.live.controller.add(LiveMessage(_message(41)));
    await tester.pumpAndSettle();
    expect(position.pixels, 0);
    final latest = find.widgetWithText(OutlinedButton, 'К последним сообщениям');
    expect(latest, findsOneWidget);
    await tester.tap(latest);
    await tester.pumpAndSettle();
    expect(position.extentAfter, lessThanOrEqualTo(1));
    expect(latest, findsNothing);
    repo.live.controller.add(LiveMessage(_message(42)));
    await tester.pumpAndSettle();
    expect(find.text('Сообщение 42').hitTestable(), findsOneWidget);
    expect(position.extentAfter, lessThanOrEqualTo(1));
  });
  testWidgets('что дальше по обращению реагирует на статус и открывает поле ввода', (tester) async {
    final repo = await _open(tester);
    final ticket = (await tester.runAsync(() => repo.ticket(1042)))!;
    final help = find.byKey(const Key('ticket-next-step'));
    final guidance = find.byKey(const Key('ticket-next-step-guidance'));
    final write = find.widgetWithText(TextButton, 'Написать в чат');
    await tester.tap(help);
    await tester.pumpAndSettle();
    for (final (status, prefix) in [
      (TicketStatus.newTicket, 'Обращение получено'),
      (TicketStatus.inProgress, 'Инженер работает'),
      (TicketStatus.waitingVendor, 'По обращению ждём обновления от поставщика'),
      (TicketStatus.resolved, 'Обращение решено'),
      (TicketStatus.inProgress, 'Инженер работает'),
    ]) {
      repo.live.controller.add(LiveTicket(Ticket(
        id: ticket.id,
        vehicleId: ticket.vehicleId,
        category: ticket.category,
        status: status,
        summary: ticket.summary,
        createdAt: ticket.createdAt,
      )));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(guidance).data, startsWith(prefix));
      expect(write, status == TicketStatus.resolved ? findsNothing : findsOneWidget);
    }
    await tester.tap(write);
    await tester.pumpAndSettle();
    expect(guidance, findsNothing);
    final input = tester.widget<TextField>(find.byKey(const Key('message')));
    expect(input.focusNode!.hasFocus, isTrue);
    expect(input.controller!.text, isEmpty);
  });

  testWidgets('ссылка «Что дальше?» видна на узком экране вместе с пояснением о записи', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(320, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _ChatRepo();
    final app = AppState(repo, signedIn: true);
    addTearDown(app.dispose);
    final ticket = (await tester.runAsync(() => repo.ticket(1042)))!;
    await tester.pumpWidget(AppScope(
      state: app,
      child: MaterialApp(
        theme: evTheme(Brightness.light),
        home: TicketChatScreen(ticket: ticket, notice: bookingSentNotice),
      ),
    ));
    await tester.pumpAndSettle();
    final help = find.widgetWithText(TextButton, 'Что дальше?');
    expect(help.hitTestable(), findsOneWidget);
    expect(find.text(bookingSentNotice), findsOneWidget);
    expect(find.text('Обращение №1042'), findsOneWidget);
    expect(find.byKey(const Key('chat-status')), findsOneWidget);
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ticket-next-step-guidance')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

}
