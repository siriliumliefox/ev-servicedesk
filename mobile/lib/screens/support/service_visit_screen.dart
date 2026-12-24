import 'package:material_ui/material_ui.dart';

import '../../app/app_state.dart';
import '../../data/models.dart';
import '../../data/service_visit.dart';
import '../../theme/app_theme.dart';
import '../../ui/format.dart';
import '../../ui/states.dart';
import 'ticket_chat_screen.dart';

String? _time(ServiceVisit visit) {
  final date = visit.confirmedMinskTime;
  if (date == null) return null;
  String two(int value) => value.toString().padLeft(2, '0');
  return '${formatDate(date)} · ${two(date.hour)}:${two(date.minute)} (Минск)';
}

class ServiceVisitsScreen extends StatefulWidget {
  const ServiceVisitsScreen({super.key});

  @override
  State<ServiceVisitsScreen> createState() => _ServiceVisitsScreenState();
}

class _ServiceVisitsScreenState extends State<ServiceVisitsScreen> {
  List<ServiceVisit> _items = const [];
  Map<int, Ticket> _tickets = const {};
  int _page = 0;
  bool _hasMore = true;
  bool _loading = false;
  Object? _error;
  bool _retryReset = true;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (_loading) return;
    final app = AppScope.read(context);
    final repo = app.repository as ServiceVisitRepository;
    setState(() {
      _loading = true;
      _error = null;
      _retryReset = reset;
    });
    try {
      final result = await repo.serviceVisits(page: reset ? 1 : _page + 1);
      var tickets = _tickets;
      if (reset && result.items.isNotEmpty) {
        try {
          tickets = {for (final t in await app.repository.tickets()) t.id: t};
        } on Exception {
          // Перечень визитов полезен и без подписей автомобилей; не подставляем текущее авто.
        }
      }
      if (!mounted) return;
      setState(() {
        _items = {
          if (!reset) for (final item in _items) item.ticketId: item,
          for (final item in result.items) item.ticketId: item,
        }.values.toList();
        _tickets = tickets;
        _page = result.page;
        _hasMore = result.hasMore;
      });
    } on Exception catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final active = _items.where((v) => !v.state.isHistory && v.state != ServiceVisitState.unknown);
    final history = _items.where((v) => v.state.isHistory);
    final unknown = _items.where((v) => v.state == ServiceVisitState.unknown);
    return Scaffold(
      appBar: AppBar(title: const Text('Визиты в сервис')),
      body: RefreshIndicator(
        onRefresh: () => _load(reset: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(EvSpace.s4),
          children: [
            if (_loading && _page == 0) const Center(child: CircularProgressIndicator()),
            if (_error != null)
              ErrorState(error: _error!, onRetry: () => _load(reset: _retryReset)),
            if (!_loading && _error == null && _items.isEmpty)
              const EmptyState(
                icon: Icons.event_note_outlined,
                title: 'Визитов пока нет',
                message: 'Карточка появится, когда инженер заведёт визит. Переписка остаётся в обращении.',
              ),
            for (final (label, visits) in [
              ('Предстоящие и текущие', active),
              ('История', history),
              ('Статус уточняется', unknown),
            ])
              if (visits.isNotEmpty) ...[
                Text(label, style: Theme.of(context).textTheme.titleMedium),
                for (final visit in visits)
                  ListTile(
                    key: Key('service-visit-${visit.ticketId}'),
                    title: Text('Обращение №${visit.ticketId}'),
                    subtitle: Text([
                      if (app.vehicles.where((v) => v.id == _tickets[visit.ticketId]?.vehicleId).firstOrNull
                          case final vehicle?)
                        '${vehicle.vehicleModel.title} · ${vehicle.vinMasked}'
                      else
                        'Авто недоступно',
                      visit.state.label,
                      if (_time(visit) case final time?) time,
                    ].join('\n')),
                    onTap: () async {
                      await Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => ServiceVisitScreen(ticketId: visit.ticketId, ticket: _tickets[visit.ticketId]),
                      ));
                      if (mounted) await _load(reset: true);
                    },
                  ),
                const SizedBox(height: EvSpace.s4),
              ],
            if (_hasMore && _page > 0 && _error == null)
              TextButton(onPressed: _loading ? null : _load, child: const Text('Показать ещё')),
          ],
        ),
      ),
    );
  }
}

class ServiceVisitScreen extends StatefulWidget {
  const ServiceVisitScreen({super.key, required this.ticketId, this.ticket, this.fromChat = false});

  final int ticketId;
  final Ticket? ticket;
  final bool fromChat;

  @override
  State<ServiceVisitScreen> createState() => _ServiceVisitScreenState();
}

class _ServiceVisitScreenState extends State<ServiceVisitScreen> {
  final _refresh = GlobalKey<RefreshIndicatorState>();
  final _requests = <int, Future<(ServiceVisit?, Ticket?)>>{};

  Future<(ServiceVisit?, Ticket?)> _fetch(int ticketId, Ticket? provided) async {
    final app = AppScope.read(context);
    final repo = app.repository as ServiceVisitRepository;
    final visit = await repo.serviceVisit(ticketId);
    if (visit != null && visit.ticketId != ticketId) throw const FormatException('Не удалось открыть карточку визита');
    if (visit == null || provided != null) return (visit, provided);
    try {
      final linked = await app.repository.ticket(ticketId);
      return (visit, linked.id == ticketId ? linked : null);
    } on Exception {
      return (visit, null);
    }
  }

  Future<(ServiceVisit?, Ticket?)> _reload() {
    final ticketId = widget.ticketId;
    final provided = widget.ticket?.id == ticketId ? widget.ticket : null;
    return _requests.putIfAbsent(ticketId, () => _fetch(ticketId, provided).whenComplete(() {
          _requests.remove(ticketId);
        }));
  }

  // Контракт не содержит времён этапов и не гарантирует, что отменённый визит был запланирован.
  static const _stages = [
    ServiceVisitState.scheduled,
    ServiceVisitState.arrived,
    ServiceVisitState.inService,
    ServiceVisitState.readyForPickup,
    ServiceVisitState.completed,
  ];

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Карточка визита')),
      body: AsyncView<(ServiceVisit?, Ticket?)>(
        key: ValueKey(widget.ticketId),
        load: _reload,
        builder: (context, data, reload) {
          final visit = data.$1;
          final linked = data.$2;
          final vehicle = app.vehicles.where((v) => v.id == linked?.vehicleId).firstOrNull;
          final current = _stages.indexOf(visit?.state ?? ServiceVisitState.unknown);
          return RefreshIndicator(
            key: _refresh,
            onRefresh: reload,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(EvSpace.s4),
              children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const Key('refresh-visit-status'),
                    onPressed: () => _refresh.currentState?.show(),
                    style: TextButton.styleFrom(minimumSize: const Size(44, 48)),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Обновить статус'),
                  ),
                ),
                if (visit == null)
                  const EmptyState(icon: Icons.event_busy_outlined, title: 'Карточка визита недоступна')
                else ...[
                  Text('Обращение №${widget.ticketId}', style: Theme.of(context).textTheme.titleMedium),
                  Text(vehicle == null ? 'Авто недоступно' : '${vehicle.vehicleModel.title} · ${vehicle.vinMasked}'),
                  const SizedBox(height: EvSpace.s4),
                  Text(visit.state.label, key: const Key('visit-state'), style: Theme.of(context).textTheme.titleLarge),
                  if (_time(visit) case final time?) Text(time, key: const Key('visit-confirmed-time')),
                  if (visit.state == ServiceVisitState.pending) const Text('Дата и время ещё не согласованы.'),
                  if (!widget.fromChat && linked != null)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton(
                        key: const Key('visit-open-ticket'),
                        onPressed: () async {
                          final ticketId = widget.ticketId;
                          await Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => TicketChatScreen(ticket: linked),
                          ));
                          if (!context.mounted || widget.ticketId != ticketId) return;
                          // Если запрос начался до возврата из чата, дожидаемся его и читаем заново.
                          try {
                            await _requests[ticketId];
                          } on Exception {
                            // Следующий запрос отобразит актуальный результат или ошибку.
                          }
                          if (context.mounted && widget.ticketId == ticketId) await reload();
                        },
                        child: const Text('Открыть обращение'),
                      ),
                    ),
                  if (current >= 0) ...[
                    const SizedBox(height: EvSpace.s4),
                    Text('Этапы визита', style: Theme.of(context).textTheme.titleMedium),
                    for (final (i, stage) in _stages.indexed)
                      ListTile(
                        leading: Icon(i < current ? Icons.check_circle_outline : Icons.circle_outlined),
                        title: Text(stage.label),
                        subtitle: Text(i == current ? 'Текущий этап' : i < current ? 'Пройден' : 'Впереди'),
                      ),
                  ],

                ],
              ],
            ),
          );
        },
      ),
    );
  }
}
