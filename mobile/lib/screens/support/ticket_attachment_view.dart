import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/models.dart';
import '../../theme/app_theme.dart';

/// Фото — миниатюра (нажатие — на весь экран), видео — открывается в системном плеере. Ссылка действует
/// 15 минут: устаревшая обновится, когда переписка перечитается (возврат в приложение, повторное открытие).
class TicketAttachmentView extends StatelessWidget {
  const TicketAttachmentView({super.key, required this.attachment, required this.color, this.showThumbnail = true});

  final TicketAttachment attachment;
  final Color color;
  final bool showThumbnail;

  void _openPhoto(BuildContext context, String url) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _PhotoScreen(url: url)));
  }

  Future<void> _openVideo(BuildContext context, Uri uri) async {
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Exception {
      // Не показываем исходный URL или исключение плеера.
    }
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Видео не открылось. Обновите список вложений и попробуйте снова.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = attachment.url;
    final photo = attachment.fileType == AttachmentType.photo;
    final label = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(photo ? Icons.image_outlined : Icons.play_circle_outline, size: EvSize.iconMd, color: color),
        const SizedBox(width: EvSpace.s1),
        Flexible(
          child: Text(photo ? 'Фото' : 'Видео', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color)),
        ),
      ],
    );
    final uri = Uri.tryParse(url ?? '');
    if (url == null || uri == null || !uri.hasAuthority || !(uri.scheme == 'https' || uri.scheme == 'http')) {
      return showThumbnail ? label : const Text('Файл недоступен');
    }
    if (!showThumbnail) {
      return TextButton.icon(
        onPressed: photo ? () => _openPhoto(context, url) : () => _openVideo(context, uri),
        icon: Icon(photo ? Icons.image_outlined : Icons.play_circle_outline),
        label: Text(photo ? 'Открыть фото' : 'Открыть видео'),
      );
    }
    if (!photo) {
      return InkWell(
        onTap: () => _openVideo(context, uri),
        child: Semantics(button: true, label: 'Открыть видео', child: label),
      );
    }
    return Semantics(
      button: true,
      label: 'Открыть фото',
      child: GestureDetector(
        onTap: () => _openPhoto(context, url),
        child: ClipRRect(
          borderRadius: const BorderRadius.all(Radius.circular(EvRadius.md)),
          child: Image.network(
            url,
            height: 160,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => label,
            loadingBuilder: (_, child, progress) => progress == null
                ? child
                : const SizedBox(height: 160, width: 120, child: Center(child: CircularProgressIndicator())),
          ),
        ),
      ),
    );
  }
}

class _PhotoScreen extends StatelessWidget {
  const _PhotoScreen({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
      body: InteractiveViewer(
        child: Center(
          child: Image.network(
            url,
            errorBuilder: (_, __, ___) => const Padding(
              padding: EdgeInsets.all(EvSpace.s4),
              child: Text(
                'Фото не загрузилось. Вернитесь, обновите список вложений и попробуйте снова.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
