import 'dart:async';

import 'package:ev_servicedesk/app/app_state.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/screens/support/support_screen.dart';
import 'package:ev_servicedesk/screens/support/ticket_create_screen.dart';
import 'package:ev_servicedesk/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('заявка на визит сохраняет пожелание после повторного открытия', (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = PrototypeRepository(latency: Duration.zero);
    final state = AppState(repo, signedIn: true);
    addTearDown(state.dispose);
    await tester.runAsync(state.refresh);
    await tester.pumpWidget(AppScope(
      state: state,
      child: MaterialApp(theme: evTheme(Brightness.light), home: const SupportScreen()),
    ));
    await tester.pumpAndSettle();

    // Start at the booking form route; after submission the real Support list is underneath it.
    final navigator = Navigator.of(tester.element(find.byType(SupportScreen)));
    unawaited(navigator.push(MaterialPageRoute<void>(
      builder: (_) => const TicketCreateScreen(vehicleId: 101, booking: ServiceBooking.maintenance),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Запись на ТО'), findsOneWidget);
    expect(find.text('Необязательно. Точные дату и время предложит инженер'), findsOneWidget);
    await tester.tap(find.byKey(const Key('visit-time-2')));
    await tester.pumpAndSettle();
    final description = find.byKey(const Key('description'));
    await tester.enterText(description, 'Плановое ТО');
    final submit = find.byKey(const Key('submit-ticket'));
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();

    const request = 'Плановое ТО\nКогда удобно приехать: Выходные';
    expect(find.text(bookingSentNotice), findsOneWidget);
    expect(find.text(request), findsOneWidget);
    final items = (await tester.runAsync(repo.tickets))!;
    final ticket = items.singleWhere((t) => t.description == request);
    expect(ticket.status, TicketStatus.newTicket);
    expect(ticket.vehicleId, 101);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Обращения'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('ticket-${ticket.id}')));
    await tester.pumpAndSettle();
    expect(find.text(request), findsOneWidget);
    expect(find.text(bookingSentNotice), findsNothing);

    await tester.tap(find.byKey(const Key('ticket-next-step')));
    await tester.pumpAndSettle();
    final guidance = find.byKey(const Key('ticket-next-step-guidance'));
    expect(tester.widget<Text>(guidance).data, startsWith('Обращение получено.'));
    expect(find.textContaining(RegExp(r'запись подтверждена', caseSensitive: false)), findsNothing);
    expect(find.text('Написать в чат'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
