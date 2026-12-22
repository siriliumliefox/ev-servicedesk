// Главный экран «Авто»: переключатель авто + интерактивная схема агрегатов + список статусов.
// Правило 3-х кликов: статус агрегата — 1 тап по зоне схемы или строке списка.
import 'package:material_ui/material_ui.dart';

import '../../app/app_state.dart';
import '../../data/models.dart';
import '../../data/service_visit.dart';
import '../../theme/app_theme.dart';
import '../../ui/status_badge.dart';
import '../../ui/demo_panel.dart';
import '../../ui/notification_bell.dart';
import '../../ui/format.dart';
import '../../ui/states.dart';
import 'aggregate_scheme.dart';
import '../profile/profile_screen.dart';
import 'aggregate_sheet.dart';
import 'vehicle_card_screen.dart';
import 'vehicle_switcher.dart';
import '../support/service_visit_screen.dart';

class CarScreen extends StatelessWidget {
  const CarScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final vehicle = app.vehicle;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: EvSpace.s2,
        title: vehicle == null ? const Text('Мой авто') : VehicleSwitcher(vehicle: vehicle),
        actions: [
          const NotificationBell(),
          IconButton(
            key: const Key('open-profile'),
            tooltip: 'Профиль',
            icon: const Icon(Icons.account_circle_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ProfileScreen())),
          ),
          const DemoButton(),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (app.repository is ServiceVisitRepository)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: EvSpace.s4),
                child: TextButton(
                  key: const Key('open-service-visits'),
                  onPressed: () => Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => const ServiceVisitsScreen())),
                  child: const Text('Визиты в сервис'),
                ),
              ),
            ),
          Expanded(child: _body(context, app, vehicle)),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, AppState app, Vehicle? vehicle) {
    if (app.loadingVehicles && app.vehicles.isEmpty) return const Center(child: CircularProgressIndicator());
    if (app.vehiclesError != null) {
      return RefreshIndicator(onRefresh: app.refresh, child: ErrorState(error: app.vehiclesError!, onRetry: app.refresh));
    }
    if (vehicle == null) {
      return RefreshIndicator(
        onRefresh: app.refresh,
        child: EmptyState(
          icon: Icons.directions_car_outlined,
          title: 'Добавьте автомобиль',
          message: 'Привяжите авто по VIN — покажем статус агрегатов, историю ТО и инструкции для вашей модели',
          action: FilledButton.icon(
            onPressed: () => openAddVehicle(context),
            icon: const Icon(Icons.add),
            label: const Text('Добавить авто'),
          ),
        ),
      );
    }
    return AsyncView<List<AggregateStatusItem>>(
      key: ValueKey(vehicle.id),
      reloadKey: (vehicle.id, app.revision),
      load: () => app.repository.aggregateStatuses(vehicle.id),
      builder: (context, statuses, reload) {
        final ordered = _byUrgency(statuses);
        final due = ordered.where((status) =>
            status.status == AggregateStatus.red || status.status == AggregateStatus.yellow);
        return RefreshIndicator(
          onRefresh: reload,
          child: ListView(
            padding: const EdgeInsets.all(EvSpace.s4),
            children: [
              _Summary(vehicle: vehicle, statuses: statuses),
              const SizedBox(height: EvSpace.s4),
              if (due.isNotEmpty) ...[
                _MaintenanceShortcut(vehicle: vehicle, status: due.first, remaining: due.length - 1),
                const SizedBox(height: EvSpace.s4),
              ],
              AggregateScheme(
                statuses: statuses,
                onTap: (s) => showAggregateSheet(context, vehicle: vehicle, status: s),
              ),
              // Список дублирует схему и показывает агрегаты без места на ней; без регламента — нечего показывать.
              if (statuses.isNotEmpty) ...[
                const SizedBox(height: EvSpace.s6),
                Text('Агрегаты', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: EvSpace.s2),
                Card(
                  child: Column(
                    children: [
                      for (final (i, s) in ordered.indexed) ...[
                        if (i > 0) const Divider(height: 1),
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final stackStatus =
                                constraints.maxWidth < 340 || MediaQuery.textScalerOf(context).scale(16) > 20;
                            final badge = StatusBadge(status: s.status);
                            return ListTile(
                              key: Key('row-${s.aggregateTypeCode}'),
                              title: Text(s.aggregateTypeName),
                              subtitle: stackStatus
                                  ? Align(
                                      alignment: AlignmentDirectional.centerStart,
                                      heightFactor: 1,
                                      child: badge,
                                    )
                                  : null,
                              trailing: stackStatus ? null : badge,
                              onTap: () => showAggregateSheet(context, vehicle: vehicle, status: s),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// Сначала то, что требует внимания: красный → жёлтый → нет данных → зелёный.
  static List<AggregateStatusItem> _byUrgency(List<AggregateStatusItem> items) {
    const order = [AggregateStatus.red, AggregateStatus.yellow, AggregateStatus.unknown, AggregateStatus.green];
    return [for (final status in order) ...items.where((item) => item.status == status)];
  }
}

class _MaintenanceShortcut extends StatelessWidget {
  const _MaintenanceShortcut({required this.vehicle, required this.status, required this.remaining});

  final Vehicle vehicle;
  final AggregateStatusItem status;
  final int remaining;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Card(
      key: const Key('maintenance-priority'),
      child: Padding(
        padding: const EdgeInsets.all(EvSpace.s4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Требует внимания', style: text.labelLarge),
            const SizedBox(height: EvSpace.s1),
            Text(status.aggregateTypeName, style: text.titleMedium),
            const SizedBox(height: EvSpace.s2),
            Align(alignment: AlignmentDirectional.centerStart, child: StatusBadge(status: status.status)),
            if (remaining > 0) ...[
              const SizedBox(height: EvSpace.s2),
              Text('Ещё требуют внимания: $remaining', style: text.bodySmall),
            ],
            const SizedBox(height: EvSpace.s2),
            OutlinedButton(
              key: const Key('open-priority-maintenance'),
              onPressed: () => showAggregateSheet(context, vehicle: vehicle, status: status),
              child: const Text('Подробнее и запись'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Сводка над схемой (U-01): «Нет данных» — не норма. Нет данных ни по одному агрегату (новое авто без истории ТО) —
/// отдельная подсказка; по части — счётчик рядом с остальными; «Все агрегаты в норме» — только если все «Заменено».
/// Пустой список — у модели нет регламента ТО: это не ошибка и не «в норме» (ADR 0023 п. 3).
(String headline, String? hint) aggregateSummary(List<AggregateStatusItem> statuses) {
  if (statuses.isEmpty) {
    return ('Регламент ТО для модели ещё не задан', 'Статусы агрегатов появятся, когда сервис заведёт регламент');
  }
  int count(AggregateStatus status) => statuses.where((s) => s.status == status).length;
  final unknown = count(AggregateStatus.unknown);
  if (unknown == statuses.length) {
    return ('Нет данных о замене: $unknown', 'Статусы появятся после ТО в сервисе');
  }
  final red = count(AggregateStatus.red);
  final yellow = count(AggregateStatus.yellow);
  final attention = [
    if (red > 0) 'Требуется замена: $red',
    if (yellow > 0) 'Скоро менять: $yellow',
    if (unknown > 0) 'Нет данных: $unknown',
  ];
  // Счётчик не разрывается переносом (неразрывные пробелы): строка переносится только между счётчиками.
  return (attention.isEmpty ? 'Все агрегаты в норме' : attention.map(_noBreak).join(' · '), null);
}

String _noBreak(String s) => s.replaceAll(' ', '\u00A0');

class _Summary extends StatelessWidget {
  const _Summary({required this.vehicle, required this.statuses});

  final Vehicle vehicle;
  final List<AggregateStatusItem> statuses;

  @override
  Widget build(BuildContext context) {
    final c = context.evColors;
    final text = Theme.of(context).textTheme;
    final (headline, hint) = aggregateSummary(statuses);
    // Карточка авто (пробег, история ТО) — 1 тап по сводке.
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const Key('open-vehicle-card'),
        onTap: () => Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => VehicleCardScreen(vehicleId: vehicle.id))),
        child: Padding(
          padding: const EdgeInsets.all(EvSpace.s4),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [
                        'Пробег ${formatKm(vehicle.mileage)}',
                        if (vehicle.currentFirmwareVersion != null) 'прошивка ${vehicle.currentFirmwareVersion}',
                      ].join(' · '),
                      style: text.bodyMedium?.copyWith(color: c.fgMuted),
                    ),
                    const SizedBox(height: EvSpace.s1),
                    Text(headline, key: const Key('summary'), style: text.titleMedium),
                    if (hint != null) Text(hint, style: text.bodyMedium?.copyWith(color: c.fgMuted)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: c.fgMuted),
            ],
          ),
        ),
      ),
    );
  }
}
