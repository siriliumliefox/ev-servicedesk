// Новое обращение (POST /tickets). Минимизация ввода (ТЗ раздел 6): авто и категория — выбором,
// описание подставляется из дерева решений / карточки агрегата; модель и прошивка прикрепляются сами.
// Запись на замену/ТО из карточки агрегата — та же форма (глава 9): пожелание по времени уходит в description,
// дату и время предлагает инженер в чате (полей визита в контракте API v1 нет).
// Фото/видео — загрузка сразу после выбора (presign → S3, ADR 0024 п. 9); «Отправить» ждёт, пока загрузятся все.
import 'package:material_ui/material_ui.dart';

import '../../app/app_state.dart';
import '../../data/models.dart';
import '../../data/retry_key.dart';
import '../../theme/app_theme.dart';
import '../../ui/info_note.dart';
import '../../ui/states.dart';
import 'attachment_tray.dart';
import 'ticket_chat_screen.dart';

/// Запись в сервис из карточки агрегата или уведомления: заголовок формы и начало описания.
enum ServiceBooking {
  replacement('Запись на замену'),
  maintenance('Запись на ТО'),
  firmware('Запись на обновление прошивки');

  const ServiceBooking(this.title);

  final String title;
}

/// «Когда удобно приехать» — пожелание клиента, необязательное (эталон C3 — 3 тапа).
const visitTimeOptions = ['Будни, утро', 'Будни, вечер', 'Выходные', 'Любое время'];

/// Запись не подтверждена, пока инженер не предложит время, — говорим об этом прямо (глава 9, C3).
const bookingSentNotice = 'Заявка на запись отправлена. Инженер предложит дату и время в этом чате';

class TicketCreateScreen extends StatefulWidget {
  const TicketCreateScreen({
    super.key,
    this.vehicleId,
    this.category,
    this.description,
    this.sourceArticleId,
    this.sourceNodeId,
    this.booking,
    this.bookingVehicleModelId,
  });

  /// Авто известно (карточка агрегата). Без него при нескольких авто на аккаунте выбор обязателен:
  /// дерево неполадок и «Новое обращение» к машине не привязаны (глава 9); единственное авто выбрано сразу.
  final int? vehicleId;
  final TicketCategory? category;
  final String? description;
  final int? sourceArticleId;
  final int? sourceNodeId;

  /// Запись на замену/ТО: вместо «Что случилось?» — «Когда удобно приехать», категория — «Агрегаты / ТО».
  final ServiceBooking? booking;

  /// Для записи из уведомления о прошивке — только машины модели уведомления.
  /// Если задан vehicleId, запись относится к этому конкретному авто.
  final int? bookingVehicleModelId;

  @override
  State<TicketCreateScreen> createState() => _TicketCreateScreenState();
}

class _TicketCreateScreenState extends State<TicketCreateScreen> {
  late int? _vehicleId = widget.vehicleId;
  late TicketCategory? _category = widget.booking != null ? TicketCategory.maintenance : widget.category;
  late final _description = TextEditingController(text: widget.description);
  // Повтор неудачной отправки той же формы — с тем же ключом: второй тикет не создаётся (#111).
  final _retryKey = RetryKey();
  late final AttachmentUploads _uploads = AttachmentUploads(AppScope.read(context).repository)
    ..addListener(() => setState(() {}));
  String? _visitTime;
  final _scroll = ScrollController();
  final _vehicleQuestion = GlobalKey();
  final _categoryQuestion = GlobalKey();
  String? _vehicleError;
  String? _categoryError;
  String? _descriptionError;
  bool _busy = false;
  bool _pickingAttachment = false;

  bool get _booking => widget.booking != null;

  @override
  void dispose() {
    _description.dispose();
    _scroll.dispose();
    _uploads.dispose();
    super.dispose();
  }

  bool get _restrictedBooking => _booking && (widget.vehicleId != null || widget.bookingVehicleModelId != null);

  List<Vehicle> _eligibleVehicles(List<Vehicle> vehicles) {
    if (!_restrictedBooking) return vehicles;
    return vehicles.where((vehicle) =>
        (widget.vehicleId == null || vehicle.id == widget.vehicleId) &&
        (widget.bookingVehicleModelId == null || vehicle.vehicleModel.id == widget.bookingVehicleModelId)).toList();
  }

  int? _selectedVehicleId(List<Vehicle> vehicles) {
    if (_restrictedBooking && _vehicleId != null && !vehicles.any((v) => v.id == _vehicleId)) return null;
    return _vehicleId ?? (vehicles.length == 1 ? vehicles.single.id : null);
  }

  /// Пожелание по времени — последней строкой описания: инженер видит его в карточке тикета и в чате.
  String get _ticketDescription => [
        _description.text.trim(),
        if (_visitTime != null) 'Когда удобно приехать: $_visitTime',
      ].join('\n');

  Future<void> _submit() async {
    if (_busy || _pickingAttachment) return;
    final app = AppScope.read(context);
    final eligible = _eligibleVehicles(app.vehicles);
    final vehicleId = _selectedVehicleId(eligible);
    setState(() {
      _vehicleError = vehicleId == null ? 'Выберите автомобиль' : null;
      _categoryError = _category == null ? 'Выберите, что случилось' : null;
      _descriptionError = _description.text.trim().isNotEmpty
          ? null
          : _booking
              ? 'Опишите, что нужно сделать'
              : 'Опишите проблему в паре слов';
    });
    if (_vehicleError != null || _categoryError != null) {
      await _revealQuestion(_vehicleError != null ? _vehicleQuestion : _categoryQuestion);
      return;
    }
    if (_descriptionError != null) return;
    final blocker = _uploads.blocker;
    if (blocker != null) {
      showErrorSnack(context, blocker);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    final description = _ticketDescription;
    final attachments = _uploads.uploaded;
    final key =
        _retryKey.forDraft([vehicleId, _category!.name, description, for (final a in attachments) a.key].join('\n'));
    try {
      final ticket = await app.repository.createTicket(TicketDraft(
        vehicleId: vehicleId!,
        category: _category!,
        description: description,
        sourceArticleId: widget.sourceArticleId,
        sourceNodeId: widget.sourceNodeId,
        attachments: attachments,
        clientRequestId: key,
      ));
      _retryKey.reset();
      if (!mounted) return;
      // Заявка на запись — пояснение остаётся над перепиской; обычное обращение — короткое уведомление.
      if (!_booking) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Обращение №${ticket.id} создано. Инженер ответит в чате')),
        );
      }
      app.refreshUnread();
      Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
        builder: (_) => TicketChatScreen(ticket: ticket, notice: _booking ? bookingSentNotice : null),
      ));
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showErrorSnack(context, e);
    }
  }

  /// «Отправить» — внизу формы, а выбор авто и категории — вверху: после длинного описания из дерева, на маленьком
  /// экране или с клавиатурой их ошибка оказывается над видимой областью, и нажатие внешне ничего не делает
  /// (глава 9, ревью M5). Прокручиваем к вопросу, чтобы были видны он сам, варианты и ошибка под ними.
  Future<void> _revealQuestion(GlobalKey question) async {
    await WidgetsBinding.instance.endOfFrame; // ошибка уже в разметке
    if (!mounted) return;
    // Вопрос далеко за кэшем ListView (элемент не построен) — сначала к началу формы: оба вопроса — в её начале.
    if (question.currentContext == null && _scroll.hasClients) {
      _scroll.jumpTo(0);
      await WidgetsBinding.instance.endOfFrame;
    }
    final target = question.currentContext;
    if (target == null || !target.mounted) return;
    await Scrollable.ensureVisible(
      target,
      duration: EvDuration.normal,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.evColors;
    final text = Theme.of(context).textTheme;
    final app = AppScope.of(context);
    final eligible = _eligibleVehicles(app.vehicles);
    final vehicleId = _selectedVehicleId(eligible);
    final vehicle = eligible.where((v) => v.id == vehicleId).firstOrNull;
    final staleBooking = _restrictedBooking && _vehicleId != null && vehicleId == null;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !_busy,
          title: Text(widget.booking?.title ?? 'Новое обращение'),
        ),
        body: SafeArea(
          child: ListView(
            controller: _scroll,
            padding: const EdgeInsets.all(EvSpace.s4),
            children: [
              if (eligible.length > 1 || _restrictedBooking) ...[
                Text(
                  _restrictedBooking ? 'Автомобиль для записи' : 'По какому автомобилю?',
                  key: _vehicleQuestion,
                  style: text.titleMedium,
                ),
                const SizedBox(height: EvSpace.s2),
                Wrap(
                  spacing: EvSpace.s2,
                  runSpacing: EvSpace.s2,
                  children: [
                    for (final v in eligible)
                      ChoiceChip(
                        key: Key('vehicle-${v.id}'),
                        label: Text('${v.vehicleModel.title} · ${v.vinMasked}'),
                        selected: v.id == vehicleId,
                        onSelected: _busy || (_restrictedBooking && eligible.length == 1 && vehicleId != null)
                            ? null
                            : (_) => setState(() {
                                  _vehicleId = v.id;
                                  _vehicleError = null;
                                }),
                      ),
                  ],
                ),
                if (_restrictedBooking && eligible.isEmpty) ...[
                  const FieldError('Автомобиль для записи недоступен'),
                  Text('Вернитесь к карточке автомобиля или уведомлению.', style: text.bodyMedium),
                ] else if (staleBooking)
                  const FieldError('Выбранный автомобиль недоступен. Выберите другой подходящий.')
                else if (_vehicleError != null)
                  FieldError(_vehicleError!),
                const SizedBox(height: EvSpace.s6),
              ],
              if (_booking) ...[
                Text('Когда удобно приехать', style: text.titleMedium),
                const SizedBox(height: EvSpace.s1),
                Text(
                  'Необязательно. Точные дату и время предложит инженер',
                  style: text.bodyMedium?.copyWith(color: c.fgMuted),
                ),
                const SizedBox(height: EvSpace.s2),
                Wrap(
                  spacing: EvSpace.s2,
                  runSpacing: EvSpace.s2,
                  children: [
                    for (final (i, option) in visitTimeOptions.indexed)
                      ChoiceChip(
                        key: Key('visit-time-$i'),
                        label: Text(option),
                        selected: _visitTime == option,
                        onSelected: _busy ? null : (selected) => setState(() => _visitTime = selected ? option : null),
                      ),
                  ],
                ),
              ] else ...[
                Text('Что случилось?', key: _categoryQuestion, style: text.titleMedium),
                const SizedBox(height: EvSpace.s2),
                Wrap(
                  spacing: EvSpace.s2,
                  runSpacing: EvSpace.s2,
                  children: [
                    for (final cat in TicketCategory.values)
                      ChoiceChip(
                        key: Key('category-${cat.name}'),
                        label: Text(cat.label),
                        selected: _category == cat,
                        onSelected: _busy ? null : (_) => setState(() {
                          _category = cat;
                          _categoryError = null;
                        }),
                      ),
                  ],
                ),
                if (_categoryError != null) FieldError(_categoryError!),
              ],
              const SizedBox(height: EvSpace.s6),
              TextField(
                key: const Key('description'),
                controller: _description,
                enabled: !_busy,
                minLines: 3,
                maxLines: 8,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  labelText: _booking ? 'Что нужно сделать' : 'Описание',
                  errorText: _descriptionError,
                ),
              ),
              const SizedBox(height: EvSpace.s4),
              Align(
                alignment: Alignment.centerLeft,
                child: AttachButton(
                  uploads: _uploads,
                  canEdit: () => !_busy,
                  picking: _pickingAttachment,
                  onPickingChanged: (picking) {
                    if (mounted) setState(() => _pickingAttachment = picking);
                  },
                ),
              ),
              if (!_uploads.isEmpty) ...[
                const SizedBox(height: EvSpace.s3),
                AttachmentTray(uploads: _uploads, enabled: !_busy),
              ],
              const SizedBox(height: EvSpace.s6),
              InfoNote(
                text: vehicle == null
                    ? 'Прикрепим автоматически модель и версию прошивки выбранного автомобиля'
                    : 'Прикрепим автоматически: ${vehicle.vehicleModel.title}'
                        '${vehicle.currentFirmwareVersion != null ? ', прошивка ${vehicle.currentFirmwareVersion}' : ''}',
              ),
              const SizedBox(height: EvSpace.s6),
              FilledButton(
                key: const Key('submit-ticket'),
                onPressed: _busy || _pickingAttachment || (_restrictedBooking && (eligible.isEmpty || staleBooking))
                    ? null
                    : _submit,
                child: _busy ? const ButtonProgress() : Text(_booking ? 'Отправить заявку' : 'Отправить'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
