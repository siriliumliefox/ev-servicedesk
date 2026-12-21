// «Поддержка»: вкладки «Неполадки» (деревья решений) и «Обращения» (тикеты/чат) + «Новое обращение».
// Правило 3-х кликов: форма тикета — 2 тапа («Поддержка» → «Новое обращение»).
import 'package:material_ui/material_ui.dart';

import '../../app/app_state.dart';
import '../../data/models.dart';
import '../../theme/app_theme.dart';
import '../../ui/demo_panel.dart';
import '../../ui/notification_bell.dart';
import '../../ui/format.dart';
import '../../ui/states.dart';
import '../learning/learning_screen.dart';
import 'decision_tree_screen.dart';
import 'ticket_chat_screen.dart';
import 'ticket_create_screen.dart';

class SupportScreen extends StatelessWidget {
  const SupportScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final vehicle = app.vehicle;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Поддержка'),
          actions: const [NotificationBell(), DemoButton()],
          bottom: const TabBar(tabs: [Tab(text: 'Неполадки'), Tab(text: 'Обращения')]),
        ),
        floatingActionButton: vehicle == null
            ? null
            : FloatingActionButton.extended(
                key: const Key('new-ticket'),
                // Авто не подставляется: при нескольких авто клиент выбирает его в форме.
                onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => const TicketCreateScreen(),
                )),
                icon: const Icon(Icons.add_comment_outlined),
                label: const Text('Новое обращение'),
              ),
        body: TabBarView(
          children: [
            _Troubleshooting(modelId: vehicle?.vehicleModel.id, revision: app.revision),
            _Tickets(revision: app.revision, hasVehicle: vehicle != null),
          ],
        ),
      ),
    );
  }
}

class _Troubleshooting extends StatelessWidget {
  const _Troubleshooting({required this.modelId, required this.revision});

  final int? modelId;
  final int revision;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return AsyncView<List<KnowledgeArticle>>(
      reloadKey: (modelId, revision),
      // Без авто — общие статьи (ADR 0024 п. 10).
      load: () => app.repository.articles(modelId, ArticleType.troubleshooting),
      isEmpty: (items) => items.isEmpty,
      empty: const EmptyState(icon: Icons.build_outlined, title: 'Инструкций по неполадкам пока нет'),
      builder: (context, items, reload) => RefreshIndicator(
        onRefresh: reload,
        child: ListView(
          // Отступ снизу — под кнопку «Новое обращение».
          padding: const EdgeInsets.fromLTRB(EvSpace.s4, EvSpace.s4, EvSpace.s4, EvSpace.s16 + EvSpace.s8),
          children: [
            Text(
              'Выберите проблему — подскажем, что сделать. Если не поможет, создадим обращение инженеру.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: context.evColors.fgMuted),
            ),
            const SizedBox(height: EvSpace.s4),
            for (final a in items) ...[
              ArticleCard(
                article: a,
                icon: Icons.build_outlined,
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => DecisionTreeScreen(article: a),
                )),
              ),
              const SizedBox(height: EvSpace.s3),
            ],
          ],
        ),
      ),
    );
  }
}

enum _TicketFilter {
  all('Все'),
  active('Активные'),
  resolved('Решённые');

  const _TicketFilter(this.label);
  final String label;

  bool includes(Ticket ticket) => switch (this) {
        all => true,
        active => ticket.status != TicketStatus.resolved,
        resolved => ticket.status == TicketStatus.resolved,
      };
}

class _Tickets extends StatefulWidget {
  const _Tickets({required this.revision, required this.hasVehicle});

  final int revision;
  final bool hasVehicle;

  @override
  State<_Tickets> createState() => _TicketsState();
}

class _TicketsState extends State<_Tickets> with AutomaticKeepAliveClientMixin<_Tickets> {
  _TicketFilter _filter = _TicketFilter.all;

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final app = AppScope.of(context);
    final cars = {for (final car in app.vehicles) car.id: car};
    return AsyncView<List<Ticket>>(
      reloadKey: widget.revision,
      load: app.repository.tickets,
      builder: (context, items, reload) {
        final filtered = items.where(_filter.includes).toList();
        final active = items.where(_TicketFilter.active.includes).length;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(EvSpace.s4, EvSpace.s2, EvSpace.s4, EvSpace.s2),
              child: Wrap(
                spacing: EvSpace.s2,
                runSpacing: EvSpace.s1,
                children: [
                  for (final (filter, count) in [
                    (_TicketFilter.all, items.length),
                    (_TicketFilter.active, active),
                    (_TicketFilter.resolved, items.length - active),
                  ])
                    ChoiceChip(
                      key: Key('ticket-filter-${filter.name}'),
                      label: Text('${filter.label} · $count'),
                      selected: _filter == filter,
                      onSelected: (_) {
                        if (_filter != filter) setState(() => _filter = filter);
                      },
                    ),
                ],
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: reload,
                child: ListView.separated(
                  key: ValueKey(_filter),
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(0, EvSpace.s2, 0, EvSpace.s16 + EvSpace.s8),
                  itemCount: filtered.isEmpty ? 1 : filtered.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    if (filtered.isEmpty) return _empty();
                    final t = filtered[i];
                    final car = cars[t.vehicleId];
                    return ListTile(
                      key: Key('ticket-${t.id}'),
                      title: Text('№${t.id} · ${t.category.label}'),
                      // Описание из дерева неполадок многострочное — дата должна оставаться видимой.
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(t.summary, maxLines: 2, overflow: TextOverflow.ellipsis),
                          if (cars.length > 1)
                            Text(
                              car == null ? 'Авто недоступно' : '${car.vehicleModel.title} · ${car.vinMasked}',
                              key: Key('ticket-${t.id}-vehicle'),
                            ),
                          Text(formatDateTime(t.createdAt), key: Key('ticket-${t.id}-date')),
                          const SizedBox(height: EvSpace.s1),
                          TicketStatusChip(status: t.status),
                        ],
                      ),
                      isThreeLine: true,
                      onTap: () async {
                        await Navigator.of(context)
                            .push(MaterialPageRoute<void>(builder: (_) => TicketChatScreen(ticket: t)));
                        if (mounted) await reload();
                      },
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _empty() {
    final (title, message) = switch (_filter) {
      _TicketFilter.active => ('Активных обращений нет', 'Выберите «Все», чтобы увидеть историю.'),
      _TicketFilter.resolved => ('Решённых обращений нет', 'Открытые обращения ищите под фильтром «Активные».'),
      _TicketFilter.all => (
          'Обращений пока нет',
          widget.hasVehicle
              ? 'Если что-то не работает, начните с вкладки «Неполадки» или создайте обращение'
              : 'Добавьте авто, чтобы создать обращение — мы прикрепим модель и версию прошивки',
        ),
    };
    return EmptyState(icon: Icons.forum_outlined, title: title, message: message);
  }
}

/// Статус тикета — подпись + иконка (не только цвет).
class TicketStatusChip extends StatelessWidget {
  const TicketStatusChip({super.key, required this.status});

  final TicketStatus status;

  @override
  Widget build(BuildContext context) {
    final c = context.evColors;
    final (icon, bg, fg) = switch (status) {
      TicketStatus.newTicket => (Icons.inbox_outlined, c.surfaceSubtle, c.infoText),
      TicketStatus.inProgress => (Icons.autorenew, c.statusYellowBg, c.statusYellowFg),
      TicketStatus.waitingVendor => (Icons.hourglass_empty, c.surfaceSubtle, c.fgMuted),
      TicketStatus.resolved => (Icons.check_circle_outline, c.statusGreenBg, c.statusGreenFg),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: EvSpace.s2, vertical: EvSpace.s1),
      decoration: BoxDecoration(color: bg, borderRadius: const BorderRadius.all(Radius.circular(EvRadius.full))),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: EvSize.iconSm, color: fg),
          const SizedBox(width: EvSpace.s1),
          Text(status.label, style: EvTypeMobile.caption.copyWith(color: fg)),
        ],
      ),
    );
  }
}
