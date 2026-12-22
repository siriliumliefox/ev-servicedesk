import 'repository.dart';

enum ServiceVisitState {
  pending('Ожидает согласования'),
  scheduled('Запланирован'),
  arrived('Автомобиль принят'),
  inService('Работы идут'),
  readyForPickup('Готов к выдаче'),
  completed('Завершён'),
  cancelled('Отменён'),
  unknown('Статус недоступен');

  const ServiceVisitState(this.label);
  final String label;

  bool get isHistory => this == completed || this == cancelled;
}

class ServiceVisit {
  const ServiceVisit({required this.ticketId, required this.state, required this.serviceTimezone, this.scheduledAt});

  final int ticketId;
  final ServiceVisitState state;
  final String serviceTimezone;
  final DateTime? scheduledAt;

  // Контракт возвращает UTC и фиксированную зону современных визитов Europe/Minsk (UTC+03).
  DateTime? get confirmedMinskTime =>
      serviceTimezone != 'Europe/Minsk' ||
              state == ServiceVisitState.pending ||
              state == ServiceVisitState.cancelled ||
              state == ServiceVisitState.unknown
          ? null
          : scheduledAt?.toUtc().add(const Duration(hours: 3));

  static DateTime? _parseZoned(String? value) {
    if (value == null || !RegExp(r'T.+(Z|[+-]\d{2}:\d{2})(Map<String, Object?> json) => ServiceVisit(
        ticketId: json['ticket_id']! as int,
        state: switch (json['state']) {
          'pending' => ServiceVisitState.pending,
          'scheduled' => ServiceVisitState.scheduled,
          'arrived' => ServiceVisitState.arrived,
          'in_service' => ServiceVisitState.inService,
          'ready_for_pickup' => ServiceVisitState.readyForPickup,
          'completed' => ServiceVisitState.completed,
          'cancelled' => ServiceVisitState.cancelled,
          _ => ServiceVisitState.unknown,
        },
        serviceTimezone: json['service_timezone']! as String,
        scheduledAt: _parseZoned(json['scheduled_start_at'] as String?),
      );
}

/// Additive, read-only client capability; never changes the legacy ticket contract.
abstract interface class ServiceVisitRepository {
  Future<Page<ServiceVisit>> serviceVisits({int page = 1});
  Future<ServiceVisit?> serviceVisit(int ticketId);
}
, caseSensitive: false).hasMatch(value)) return null;
    return DateTime.tryParse(value);
  }

  factory ServiceVisit.fromJson(Map<String, Object?> json) => ServiceVisit(
        ticketId: json['ticket_id']! as int,
        state: switch (json['state']) {
          'pending' => ServiceVisitState.pending,
          'scheduled' => ServiceVisitState.scheduled,
          'arrived' => ServiceVisitState.arrived,
          'in_service' => ServiceVisitState.inService,
          'ready_for_pickup' => ServiceVisitState.readyForPickup,
          'completed' => ServiceVisitState.completed,
          'cancelled' => ServiceVisitState.cancelled,
          _ => ServiceVisitState.unknown,
        },
        serviceTimezone: json['service_timezone']! as String,
        scheduledAt: DateTime.tryParse(json['scheduled_start_at'] as String? ?? ''),
      );
}

/// Additive, read-only client capability; never changes the legacy ticket contract.
abstract interface class ServiceVisitRepository {
  Future<Page<ServiceVisit>> serviceVisits({int page = 1});
  Future<ServiceVisit?> serviceVisit(int ticketId);
}
