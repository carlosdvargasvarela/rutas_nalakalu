# La unidad mínima de entrega: un {OrderItem} dentro de una {Delivery}
# concreta. Su status avanza por el flujo operativo de la entrega
# (pending → confirmed → in_plan → in_route → delivered, con salidas a
# rescheduled/cancelled/failed) y sus cambios disparan, en cascada, el
# recálculo del status de {OrderItem} y de {Delivery} (ver callbacks abajo).
class DeliveryItem < ApplicationRecord
  include ActionView::RecordIdentifier
  include HasDisplayStatus

  DISPLAY_STATUS_LABELS = {
    "pending" => "Pendiente de confirmar",
    "confirmed" => "Confirmado",
    "in_plan" => "En plan de entregas",
    "in_route" => "En ruta",
    "delivered" => "Entregado",
    "rescheduled" => "Reprogramado",
    "cancelled" => "Cancelado",
    "failed" => "Entrega fracasada",
    "loaded_on_truck" => "Cargado en camión",
    "warehousing" => "En bodegaje",
    "archived" => "Archivado"
  }.freeze

  HIDDEN_BY_DEFAULT = DISPLAY_STATUS_LABELS.values_at("rescheduled", "archived").freeze

  has_paper_trail
  belongs_to :delivery
  belongs_to :order_item
  has_many :delivery_item_notes, dependent: :destroy

  accepts_nested_attributes_for :order_item

  # ============================================================================
  # ENUMS
  # ============================================================================

  enum status: {
    pending: 0,
    confirmed: 1,
    in_plan: 2,
    in_route: 3,
    delivered: 4,
    rescheduled: 5,
    cancelled: 6,
    failed: 7,
    loaded_on_truck: 8,
    warehousing: 9,
    archived: 10
  }

  enum load_status: {
    unloaded: 0,
    loaded: 1,
    missing: 2
  }, _prefix: :load

  MISSING_REASONS = {
    "no_stock" => "No hay en bodega",
    "damaged" => "Dañado",
    "other" => "Otro"
  }.freeze

  # ============================================================================
  # SCOPES
  # ============================================================================

  # Estados que cualquier rol (no solo admin) puede ver en un plan ya armado.
  # cancelled/failed/rescheduled/warehousing quedan afuera porque confunden a
  # logística/vendedores — un producto cancelado no debería seguir
  # apareciendo como si fuera parte de la entrega.
  # ponytail: delivered sale de la ruta para no-admins (vista, Excel, PDF); admin y chofer (visible_to_driver?) lo ven.
  VISIBLE_TO_ALL_STATUSES = %w[pending confirmed in_plan in_route loaded_on_truck].freeze

  scope :service_cases, -> { where(service_case: true) }
  scope :eligible_for_plan, -> { where.not(status: [:delivered, :cancelled, :rescheduled, :loaded_on_truck, :warehousing, :failed, :archived]) }
  scope :not_archived, -> { where.not(status: :archived) }
  scope :eligible_for_plan_for_others, -> { where(status: VISIBLE_TO_ALL_STATUSES) }
  scope :loaded_items, -> { where(load_status: :loaded) }
  scope :unloaded_items, -> { where(load_status: :unloaded) }
  scope :missing_items, -> { where(load_status: :missing) }
  scope :bulk_actionable, -> { where.not(status: %i[delivered rescheduled cancelled failed warehousing archived]) }
  scope :bulk_confirmable, -> { where(status: :pending) }
  scope :bulk_deconfirmable, -> { where(status: :confirmed) }
  scope :bulk_deliverable, -> { where(status: %i[pending confirmed in_plan in_route loaded_on_truck]) }
  scope :bulk_cancellable, -> { where(status: %i[pending confirmed in_plan]) }
  scope :bulk_reschedulable, -> { where(status: %i[pending confirmed in_plan]) }

  # Si solo hay estados ocultables no oculta nada: la lista quedaría vacía.
  def self.statuses_hidden_by_default(labels)
    (labels - HIDDEN_BY_DEFAULT).empty? ? [] : HIDDEN_BY_DEFAULT
  end

  # En Ruby y no en SQL: order_items.product trae acentos y mayúsculas mezcladas.
  def self.by_product
    all.sort_by { |item| [I18n.transliterate(item.product.to_s.strip).downcase, item.id] }
  end

  # ============================================================================
  # VALIDACIONES
  # ============================================================================

  validates :order_item_id, uniqueness: {scope: :delivery_id, message: "ya existe en esta entrega"}

  # ============================================================================
  # CALLBACKS
  # ============================================================================

  after_update :update_order_item_status
  after_update :notify_reschedule, if: :saved_change_to_delivery_id?
  after_commit :recalculate_delivery_status, on: [:create, :update]
  after_update :trigger_delivery_recalculation, if: :saved_change_to_load_status?
  after_update_commit :broadcast_item_row_update
  after_update_commit :broadcast_loading_refresh, if: :saved_change_to_load_status?

  # ============================================================================
  # MÉTODOS PÚBLICOS
  # ============================================================================

  # Marca el item como cargado en camión.
  #
  # @raise [StandardError] si el item no está en un estado bulk-actionable
  # @return [void]
  def mark_loaded!
    raise StandardError, "No se puede cargar un producto en estado #{status}." unless bulk_actionable?

    transaction do
      update!(load_status: :loaded, status: :loaded_on_truck, missing_reason: nil)
      delivery.recalculate_load_status!
    end
  end

  # Revierte la carga: vuelve el item a load_status :unloaded y status :pending.
  #
  # @return [void]
  def mark_unloaded!
    transaction do
      update!(load_status: :unloaded, status: :pending, missing_reason: nil)
      delivery.recalculate_load_status!
    end
  end

  # Marca el item como faltante al momento de cargar el camión.
  #
  # @return [void]
  def mark_missing!(reason: nil, actor: nil)
    transaction do
      update!(load_status: :missing, missing_reason: MISSING_REASONS.key?(reason.to_s) ? reason.to_s : nil)
      delivery.recalculate_load_status!
    end
    notify_missing(actor)
  end

  # @return [String, nil] motivo legible del faltante
  def missing_reason_label
    MISSING_REASONS[missing_reason]
  end

  # @return [String] etiqueta legible del load_status
  def display_load_status
    case load_status
    when "unloaded" then "Sin cargar"
    when "loaded" then "Cargado"
    when "missing" then "Faltante"
    else load_status.to_s.humanize
    end
  end

  # @param user [User, nil]
  # @return [ActiveRecord::Relation<DeliveryItem>]
  def self.eligible_for_plan_for(user)
    return eligible_for_plan if user&.production_manager?
    eligible_for_plan_for_others
  end

  # @return [void]
  def update_order_item_status
    order_item.update_status_based_on_deliveries if order_item.present?
  end

  # @return [void]
  def mark_as_delivered!
    # No usar transaction aquí — el caller (Delivery#mark_as_delivered!) ya abre una
    update!(status: :delivered)
    # El callback after_commit :recalculate_delivery_status se encarga del resto
  end

  # Mismo criterio que el scope eligible_for_plan_for_others, pero sobre un
  # registro ya cargado en memoria (evita una query extra cuando se filtra
  # una colección ya preloaded, ej. delivery.delivery_items.select(&:visible_to_all?)).
  # @return [Boolean]
  def visible_to_all?
    status.in?(VISIBLE_TO_ALL_STATUSES)
  end

  # El chofer sí ve lo ya entregado (para el resto de no-admins se oculta).
  # @return [Boolean]
  def visible_to_driver?
    visible_to_all? || delivered?
  end

  # @return [Boolean] true si el status admite acciones masivas (bulk actions)
  def bulk_actionable?
    !status.in?(%w[delivered rescheduled cancelled failed warehousing archived])
  end

  # @return [Integer]
  def quantity
    quantity_delivered || 0
  end

  # @return [String]
  def product
    order_item.product
  end

  # @return [Boolean] true si tiene al menos una nota abierta
  def notes_open?
    delivery_item_notes.open.exists?
  end

  private

  # Notifica a logística/admin y al driver del plan (si hay) que el item fue reagendado.
  #
  # @return [void]
  def notify_reschedule
    users = User.where(role: [:logistics, :admin]).to_a
    users << delivery.delivery_plan.driver if delivery.delivery_plan&.driver
    message = "El item '#{order_item.product}' del pedido #{order_item.order.number} fue reagendado para #{delivery.delivery_date.strftime("%d/%m/%Y")}."
    NotificationService.create_for_users(users.compact.uniq, self, message)
  end

  # Avisa a logística/admin que un producto quedó faltante al cargar.
  # @return [void]
  def notify_missing(actor)
    users = User.where(role: [:logistics, :admin]).where.not(id: actor&.id).to_a
    message = "Faltante al cargar: '#{order_item.product}' del pedido #{order_item.order.number}" \
      "#{" (#{missing_reason_label})" if missing_reason_label}."
    NotificationService.create_for_users(users, self, message)
  end

  # @return [void]
  def trigger_delivery_recalculation
    delivery&.recalculate_load_status!
  end

  # @return [void]
  def recalculate_delivery_status
    delivery&.update_status_based_on_items
  end

  # @return [void]
  # Sincroniza en vivo la bitácora de carga abierta por otros operarios.
  def broadcast_loading_refresh
    plan = delivery&.delivery_plan
    Turbo::StreamsChannel.broadcast_refresh_later_to(plan) if plan
  end

  def broadcast_item_row_update
    broadcast_replace_to(
      "delivery_#{delivery_id}_items",
      target: dom_id(self),
      partial: "deliveries/show_partials/product_item_row",
      locals: {item: self, delivery: delivery}
    )
  end
end
