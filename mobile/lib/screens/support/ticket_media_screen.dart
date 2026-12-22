import 'package:material_ui/material_ui.dart';

import '../../app/app_state.dart';
import '../../data/models.dart';
import '../../theme/app_theme.dart';
import '../../ui/format.dart';
import '../../ui/states.dart';
import 'ticket_attachment_view.dart';

class TicketMediaScreen extends StatefulWidget {
  const TicketMediaScreen({super.key, required this.ticketId});

  final int ticketId;

  @override
  State<TicketMediaScreen> createState() => _TicketMediaScreenState();
}

class _TicketMediaScreenState extends State<TicketMediaScreen> {
  Future<List<_MediaItem>>? _loading;

  Future<List<_MediaItem>> _load() => _loading ??= _fetch().whenComplete(() {
        _loading = null;
      });

  Future<List<_MediaItem>> _fetch() async {
    final ticketId = widget.ticketId;
    final repository = AppScope.read(context).repository;
    // Протухшие ссылки обновляем из обеих частей того же обращения.
    // Ошибка любой части не означает, что вложений нет.
    final detail = await repository.ticket(ticketId);
    if (detail.id != ticketId) throw const FormatException('Не удалось открыть вложения этого обращения');
    final messages = await repository.messages(ticketId);
    final unique = {for (final message in messages) message.id: message}.values.toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    return [
      for (final (index, attachment) in detail.attachments.indexed)
        _MediaItem('original-$index', attachment, 'Исходное обращение', detail.createdAt),
      for (final message in unique)
        for (final (index, attachment) in message.attachments.indexed)
          _MediaItem('message-${message.id}-$index', attachment, message.authorName, message.createdAt),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Фото и видео')),
      body: AsyncView<List<_MediaItem>>(
        reloadKey: widget.ticketId,
        load: _load,
        builder: (context, items, reload) => RefreshIndicator(
          onRefresh: reload,
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(EvSpace.s4),
            itemCount: items.isEmpty ? 2 : items.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const Key('refresh-ticket-media'),
                    onPressed: reload,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Обновить список'),
                  ),
                );
              }
              if (items.isEmpty) {
                return const EmptyState(
                  icon: Icons.perm_media_outlined,
                  title: 'Фото и видео пока нет',
                  message: 'Здесь появятся вложения из этого обращения и переписки.',
                );
              }
              final item = items[index - 1];
              return Card(
                key: Key('media-${item.key}'),
                child: Padding(
                  padding: const EdgeInsets.all(EvSpace.s3),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.attachment.fileType == AttachmentType.photo ? 'Фото' : 'Видео',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(item.source),
                      Text(formatDateTime(item.at)),
                      TicketAttachmentView(
                        attachment: item.attachment,
                        color: context.evColors.fgMuted,
                        showThumbnail: false,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _MediaItem {
  const _MediaItem(this.key, this.attachment, this.source, this.at);

  final String key;
  final TicketAttachment attachment;
  final String source;
  final DateTime at;
}
