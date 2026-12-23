// Explicit opt-in: mobile/scripts/e2e_visit_acceptance.sh. No _test.dart suffix by design.
import 'package:ev_servicedesk/data/api/token_store.dart';
import 'package:ev_servicedesk/data/http_repository.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:ev_servicedesk/screens/support/service_visit_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

const _phone = String.fromEnvironment('E2E_VISIT_PHONE');
const _code = String.fromEnvironment('E2E_CODE');
const _confirmedTime = '2 дек. 2099 · 01:30 (Минск)';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  WidgetController.hitTestWarningShouldBeFatal = true;

  testWidgets('Визиты двух авто: время по Минску, готов к выдаче, отмена и связанное обращение', (tester) async {
    expect(apiBaseUrl, isNotEmpty);
    expect(_phone, startsWith('+375'));
    expect(_code, isNotEmpty);
    await (await SecureTokenStore.open()).clear();
    final repository = await createRepository();
    expect(repository, isA<HttpClientRepository>());
    await tester.pumpWidget(EvServiceDeskApp(repository: repository));

    await requestCode(tester, _phone);
    await tester.enterText(find.byKey(const Key('code')), _code);
    await tapLikeUser(tester, find.descendant(of: find.byKey(const Key('consent')), matching: find.byType(Checkbox)));
    await tapLikeUser(tester, find.text('Войти'));

    final entry = find.byKey(const Key('open-service-visits'));
    await waitFor(tester, entry);
    final tickets = await repository.tickets();
    final vehicles = await repository.vehicles();
    expect(vehicles, hasLength(2));
    final scheduled = tickets.singleWhere((t) => t.summary == 'Визит E2E: запланирован');
    final ready = tickets.singleWhere((t) => t.summary == 'Визит E2E: готов к выдаче');
    final cancelled = tickets.singleWhere((t) => t.summary == 'Визит E2E: отменён');
    final first = vehicles.singleWhere((v) => v.vin.endsWith('9001'));
    final second = vehicles.singleWhere((v) => v.vin.endsWith('9002'));
    expect([scheduled.vehicleId, ready.vehicleId, cancelled.vehicleId], [first.id, second.id, first.id]);
    await tapLikeUser(tester, entry);

    final list = find.byType(ServiceVisitsScreen);
    final card = find.byType(ServiceVisitScreen);
    final state = find.byKey(const Key('visit-state'));
    final time = find.byKey(const Key('visit-confirmed-time'));

    Future<void> checkVisit(int ticketId, String label, String maskedVin, {required bool dated}) async {
      final tile = find.byKey(Key('service-visit-$ticketId'));
      await waitFor(tester, list);
      await waitFor(tester, find.text('Предстоящие и текущие'));
      await revealIn(tester, list, tile);
      expect(find.descendant(of: tile, matching: find.textContaining(maskedVin)), findsOneWidget);
      await tapLikeUser(tester, tile);
      await waitFor(tester, state);
      expect(tester.widget<Text>(state).data, label);
      expect(find.descendant(of: card, matching: find.textContaining(maskedVin)), findsOneWidget);
      if (dated) {
        expect(tester.widget<Text>(time).data, _confirmedTime);
      } else {
        expect(time, findsNothing);
      }
    }

    Future<void> back() async {
      await tapLikeUser(tester, find.byType(BackButton));
      await tester.pumpAndSettle();
    }

    await checkVisit(scheduled.id, 'Запланирован', first.vinMasked, dated: true);
    await back();
    await checkVisit(ready.id, 'Готов к выдаче', second.vinMasked, dated: true);
    final openTicket = find.byKey(const Key('visit-open-ticket'));
    await revealIn(tester, card, openTicket);
    await tapLikeUser(tester, openTicket);
    await waitFor(tester, find.byKey(const Key('chat-messages')));
    final status = find.descendant(of: find.byKey(const Key('chat-status')), matching: find.text('В работе'));
    await waitFor(tester, status);
    expect(find.text('Визит E2E: готов к выдаче'), findsOneWidget);
    await back();
    await back();

    await checkVisit(cancelled.id, 'Отменён', first.vinMasked, dated: false);
    expect(find.text(_confirmedTime), findsNothing);
    // Finish the original visit checks before entering notifications. Reuse the
    // real owner session rather than reaching the SMS resend cooldown again.
    await back();
    await back();
    final bell = find.byKey(const Key('notification-bell'));
    await waitFor(tester, bell);
    final ticket = (await repository.tickets()).singleWhere((t) => t.summary == 'Визит E2E: выдача завершена');
    final event = (await repository.notifications())
        .where((n) => n.type == NotificationType.serviceVisitReady && n.ticketId == ticket.id)
        .single;
    expect(event.readAt, isNull);
    await tapLikeUser(tester, bell);
    final row = find.byKey(Key('notification-${event.id}'));
    await waitFor(tester, row);
    await tapLikeUser(tester, row);

    final title = find.byKey(const Key('notification-title'));
    await waitFor(tester, title);
    expect(tester.widget<Text>(title).data, 'Автомобиль готов к выдаче');
    await tapLikeUser(tester, find.byKey(const Key('open-ready-notification-visit')));
    await waitFor(tester, state);
    expect(tester.widget<ServiceVisitScreen>(card).ticketId, ticket.id);
    expect(tester.widget<Text>(state).data, 'Завершён');
  });
}
