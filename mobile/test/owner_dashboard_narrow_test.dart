import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:ev_servicedesk/screens/car/car_screen.dart';
import 'package:ev_servicedesk/ui/status_badge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('мой автомобиль: список агрегатов помещается и открывает карточку на 320 px', (tester) async {
    tester.view.physicalSize = const Size(320, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(EvServiceDeskApp(
      repository: PrototypeRepository(latency: Duration.zero),
      signedIn: true,
    ));
    // A render assertion can schedule a replacement frame; cap the test's own wait.
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
    final dashboardScroll = find.descendant(of: find.byType(CarScreen), matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(find.text('Агрегаты'), 220, scrollable: dashboardScroll);
    expect(find.text('Агрегаты'), findsOneWidget);
    final firstRow = find.byWidgetPredicate(
      (widget) => widget is ListTile && widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith('row-'),
    ).first;
    await tester.scrollUntilVisible(firstRow, 160, scrollable: dashboardScroll);
    await tester.pumpAndSettle();
    expect(find.descendant(of: firstRow, matching: find.byType(StatusBadge)), findsOneWidget);
    await tester.tap(firstRow);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
