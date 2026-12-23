// Модели клиентского приложения — подмножество схем docs/openapi.yaml (API v1, ADR 0007).
// Имена полей совпадают с контрактом; JSON-сериализация — глава 18 (реальный API).
import '../ui/status_badge.dart';

export '../ui/status_badge.dart' show AggregateStatus;

/// VehicleModel / VehicleModelInfo.
class VehicleModel {
  const VehicleModel({required this.id, required this.brand, required this.model, this.trim});

  final int id;
  final String brand;
  final String model;
  final String? trim;

  String get title => '$brand $model';
}

/// Vehicle.
class Vehicle {
  const Vehicle({
    required this.id,
    required this.vin,
    required this.mileage,
    required this.vehicleModel,
    this.currentFirmwareVersion,
  });

  final int id;
  final String vin;
  final int mileage;
  final VehicleModel vehicleModel;
  final String? currentFirmwareVersion;

  /// VIN — ПД (N-07): на экране показываются только последние 4 символа.
  String get vinMasked => '•••• ${vin.substring(vin.length - 4)}';
}

/// AggregateStatus (элемент /vehicles/{id}/aggregate-statuses). Расчёт — глава 5.
class AggregateStatusItem {
  const AggregateStatusItem({
    required this.aggregateTypeCode,
    required this.aggregateTypeName,
    required this.status,
    this.percentage,
    this.lastReplacedAt,
    this.lastReplacedMileage,
    this.remainingKm,
    this.remainingDays,
  });

  final String aggregateTypeCode;
  final String aggregateTypeName;
  final AggregateStatus status;
  final double? percentage;
  final DateTime? lastReplacedAt;
  final int? lastReplacedMileage;
  final int? remainingKm;
  final int? remainingDays;
}

/// MaintenanceRecord.kind: замена агрегата сбрасывает выработку, работа (осмотр, долив) — нет (ADR 0023).
enum MaintenanceKind {
  replacement('Замена'),
  work('Работа');

  const MaintenanceKind(this.label);

  final String label;
}

/// MaintenanceRecord.
class MaintenanceRecord {
  const MaintenanceRecord({
    required this.id,
    required this.aggregateTypeCode,
    required this.performedAt,
    required this.mileageAtService,
    required this.kind,
    this.description,
  });

  final int id;
  final String? aggregateTypeCode;
  final DateTime performedAt;
  final int mileageAtService;
  final MaintenanceKind kind;
  final String? description;
}

/// Ticket.category.
enum TicketCategory {
  navigation('Навигация'),
  audio('Звук'),
  sim('SIM-связь'),
  appCrash('Сбой приложения'),
  maintenance('Агрегаты / ТО');

  const TicketCategory(this.label);

  final String label;
}

/// Ticket.status — подписи из глоссария; у клиента «обращение» — «Новое» (согласование рода, глава 9).
enum TicketStatus {
  newTicket('Новое'),
  inProgress('В работе'),
  waitingVendor('Ожидает вендора'),
  resolved('Решено');

  const TicketStatus(this.label);

  final String label;
}

/// TicketAttachmentInput.file_type.
enum AttachmentType { photo, video }

/// Вложение тикета или сообщения в ответе API (ADR 0024 п. 9): url — ссылка на скачивание на 15 минут; в прототипе нет.
class TicketAttachment {
  const TicketAttachment({required this.fileName, required this.fileType, this.url});

  final String fileName;
  final AttachmentType fileType;
  final String? url;
}

/// Файл, загруженный в S3 и готовый к привязке к тикету или сообщению (TicketAttachmentInput).
class UploadedAttachment {
  const UploadedAttachment({required this.fileName, required this.fileType, required this.key});

  final String fileName;
  final AttachmentType fileType;

  /// Ключ объекта (PresignResponse.file_url).
  final String key;
}

/// Файл, выбранный на устройстве, до загрузки.
class LocalAttachment {
  const LocalAttachment({required this.path, required this.fileType, required this.sizeBytes});

  final String path;
  final AttachmentType fileType;
  final int sizeBytes;

  String get fileName => path.split('/').last;
  String get extension => fileName.contains('.') ? fileName.split('.').last.toLowerCase() : '';
}

/// Ticket / TicketDetail (поля, нужные клиенту).
class Ticket {
  const Ticket({
    required this.id,
    required this.vehicleId,
    required this.category,
    required this.status,
    required this.summary,
    required this.createdAt,
    this.description,
    this.attachments = const [],
  });

  final int id;
  final int vehicleId;
  final TicketCategory category;
  final TicketStatus status;

  /// Краткое описание (Ticket.summary, до 140 символов) — для списка обращений.
  final String summary;
  final DateTime createdAt;

  /// Полное описание и вложения обращения — только в карточке (TicketDetail): в переписку они не входят,
  /// чат показывает их первым сообщением клиента.
  final String? description;
  final List<TicketAttachment> attachments;
}

/// TicketCreateRequest.
class TicketDraft {
  const TicketDraft({
    required this.vehicleId,
    required this.category,
    required this.description,
    this.sourceArticleId,
    this.sourceNodeId,
    this.attachments = const [],
    this.clientRequestId,
  });

  final int vehicleId;
  final TicketCategory category;
  final String description;
  final int? sourceArticleId;
  final int? sourceNodeId;
  final List<UploadedAttachment> attachments;

  /// Ключ повтора (ADR 0031): повтор этого черновика после обрыва связи не создаёт второй тикет.
  final String? clientRequestId;
}

/// TicketMessage.
class TicketMessage {
  const TicketMessage({
    required this.id,
    required this.fromClient,
    required this.authorName,
    required this.body,
    required this.createdAt,
    this.attachments = const [],
  });

  final int id;
  final bool fromClient;
  final String authorName;
  final String body;
  final DateTime createdAt;
  final List<TicketAttachment> attachments;
}

/// KnowledgeArticle.article_type.
enum ArticleType { guide, troubleshooting }

/// KnowledgeArticle.
class KnowledgeArticle {
  const KnowledgeArticle({
    required this.id,
    required this.vehicleModelId,
    required this.articleType,
    required this.title,
    required this.content,
    this.category,
  });

  final int id;
  final int? vehicleModelId;
  final ArticleType articleType;
  final String title;
  final String content;

  /// Категория тикета при эскалации из дерева решений (подстановка в форму, минимизация ввода).
  final TicketCategory? category;
}

/// DecisionTreeOption.
class DecisionTreeOption {
  const DecisionTreeOption({required this.label, this.nextNodeId});

  final String label;
  final int? nextNodeId;
}

/// DecisionTreeNode.
class DecisionTreeNode {
  const DecisionTreeNode({
    required this.id,
    required this.articleId,
    required this.questionText,
    this.options = const [],
    this.isRoot = false,
    this.isEscalation = false,
  });

  final int id;
  final int articleId;
  final String questionText;
  final List<DecisionTreeOption> options;
  final bool isRoot;
  final bool isEscalation;

  /// Лист без эскалации — проблема решена.
  bool get isResolved => options.isEmpty && !isEscalation;
}

/// Notification.type.
enum NotificationType {
  firmware('Прошивка'),
  maintenance('ТО'),
  news('Новости'),
  promo('Акции'),
  serviceVisitReady('Выдача');

  const NotificationType(this.label);

  final String label;

  /// Новости и акции — вкладка «Новости»; прошивки и ТО — только в центре уведомлений (ADR 0024 п. 6).
  bool get isNews => this == news || this == promo;
}

/// NotificationListItem.
class NotificationItem {
  const NotificationItem({
    required this.id,
    required this.type,
    required this.message,
    required this.createdAt,
    this.readAt,
    this.vehicleId,
    this.targetVehicleModelId,
    this.ticketId,
  });

  final int id;
  final NotificationType type;
  final String message;
  final DateTime createdAt;
  final DateTime? readAt;

  /// Авто напоминания о ТО (type=maintenance) — запись на ТО из уведомления.
  final int? vehicleId;

  /// Модель уведомления о прошивке (type=firmware) — запись на обновление авто этой модели (#113).
  final int? targetVehicleModelId;

  /// Тикет визита только для service_visit_ready; не равен произвольному deep link.
  final int? ticketId;

  bool get isRead => readAt != null;

  /// В контракте только message: заголовок — первая строка, текст — остальное.
  String get title =>
      type == NotificationType.serviceVisitReady ? 'Автомобиль готов к выдаче' : message.split('\n').first;
  String get body => type == NotificationType.serviceVisitReady
      ? 'Сервис сообщил о готовности автомобиля. Актуальный статус можно посмотреть в карточке визита.'
      : message.split('\n').skip(1).join('\n').trim();

  NotificationItem markRead(DateTime at) => NotificationItem(
        id: id,
        type: type,
        message: message,
        createdAt: createdAt,
        readAt: at,
        vehicleId: vehicleId,
        targetVehicleModelId: targetVehicleModelId,
        ticketId: ticketId,
      );
}
