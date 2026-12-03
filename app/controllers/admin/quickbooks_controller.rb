class Admin::QuickbooksController < ApplicationController
  helper_method :missing_fields

  def show
    @setting = AppSetting.find_or_initialize_by(key: "qb_sync_from_date")
    authorize @setting
    @standby_orders = Order.where(qb_standby: true).includes(:client, :seller, :order_items, deliveries: :delivery_address)
      .order(created_at: :desc).to_a
    @taken_numbers = Order.where(qb_standby: false, number: @standby_orders.map(&:number)).pluck(:number)
    @standby = QbStandbyOrder.order(created_at: :desc)
  end

  def edit_standby
    authorize AppSetting.new(key: "qb_sync_from_date"), :update?
    @order = Order.find_by!(id: params[:id], qb_standby: true)
    @delivery = @order.deliveries.first
    @sellers = Seller.where.not(seller_code: ProcessQuickbooksXmlJob::PLACEHOLDER_SELLER_CODE).order(:name)
    @number_taken = Order.exists?(number: @order.number, qb_standby: false)
  end

  # Corrige dirección y productos de un pedido en stand-by (sigue sin ser operativo).
  def update_standby
    authorize AppSetting.new(key: "qb_sync_from_date"), :update?
    order = Order.find_by!(id: params[:id], qb_standby: true)
    delivery = order.deliveries.first
    Order.transaction do
      old_client = order.client
      client_name = params[:client_name].to_s.strip
      order.client = Client.find_or_create_by!(name: client_name) if client_name.present?
      order.seller = Seller.find(params[:seller_id]) if params[:seller_id].present?
      order.save!
      if params[:delivery_date].present?
        delivery.update_columns(delivery_date: Date.parse(params[:delivery_date]))
      end
      # la dirección pertenece al cliente: si cambia el cliente o el texto, se re-asocia
      address_text = params[:address].to_s.strip.presence || delivery.delivery_address.address
      if order.client != old_client || address_text != delivery.delivery_address.address
        delivery.update_columns(delivery_address_id: order.client.delivery_addresses.find_or_create_by!(address: address_text).id)
      end
      (params[:items] || {}).each do |id, attrs|
        item = order.order_items.find(id)
        if attrs[:remove] == "1"
          item.destroy!
        else
          qty = attrs[:quantity].to_i
          item.update!(product: attrs[:product].to_s.strip, quantity: qty)
          delivery.delivery_items.where(order_item: item).update_all(quantity_delivered: qty)
        end
      end
      if params[:new_product].to_s.strip.present?
        qty = params[:new_quantity].to_i.clamp(1, 100_000)
        item = order.order_items.create!(product: params[:new_product].strip, quantity: qty, status: :in_production)
        delivery.delivery_items.create!(order_item: item, quantity_delivered: qty, status: :pending)
      end
    end
    return release if params[:release].present?
    redirect_to admin_edit_standby_quickbooks_path(order), notice: "Cambios guardados (sigue en stand-by)."
  rescue ActiveRecord::RecordInvalid, Date::Error => e
    redirect_to admin_edit_standby_quickbooks_path(params[:id]), alert: e.message
  end

  def release
    authorize AppSetting.new(key: "qb_sync_from_date"), :update?
    order = Order.find_by!(id: params[:id], qb_standby: true)
    # los errores se corrigen en la pantalla de revisión, así que se vuelve ahí
    fail_to = ->(msg) { redirect_to admin_edit_standby_quickbooks_path(order), alert: msg }
    missing = missing_fields(order)
    return fail_to.("Falta definir #{missing.to_sentence} antes de liberarlo.") if missing.any?
    number = params[:number].to_s.strip.presence || order.number
    # Reemplazar: el pedido operativo con ese número (el incorrecto) se renombra y este toma su número.
    rename_to = "#{number}-ANULADO" if params[:replace_existing] == "1"
    existing = Order.find_by(number: number, qb_standby: false)
    if existing && !rename_to
      return fail_to.("#{number} ya existe: cambie el número o marque «Reemplazar al existente».")
    end
    if existing && Order.exists?(number: rename_to)
      return fail_to.("#{rename_to} ya existe: cambie el número.")
    end
    Order.transaction do
      existing&.update!(number: rename_to)
      order.update_columns(number: number, qb_standby: false, qb_standby_reason: nil)
      order.deliveries.pending_review.update_all(status: Delivery.statuses[:scheduled])
    end
    redirect_to admin_quickbooks_path, notice: existing ? "#{number} liberado; el anterior quedó como #{rename_to}." : "#{number} liberado."
  end

  # Vuelve a procesar un pedido que dio error (p. ej. después de crear el vendedor que faltaba).
  def retry_error
    authorize AppSetting.new(key: "qb_sync_from_date"), :update?
    held = QbStandbyOrder.find(params[:id])
    ProcessQuickbooksXmlJob.new.perform([held.payload])
    if Order.exists?(qb_txn_id: held.qb_txn_id)
      held.destroy!
      redirect_to admin_quickbooks_path, notice: "#{held.order_number} cargado."
    else
      redirect_to admin_quickbooks_path, alert: "#{held.order_number} sigue con error: #{held.reload.reason}"
    end
  end

  def update
    @setting = AppSetting.find_or_initialize_by(key: "qb_sync_from_date")
    authorize @setting

    date_str = params[:from_date].presence
    if date_str.blank?
      redirect_to admin_quickbooks_path, alert: "Debe ingresar una fecha."
      return
    end

    AppSetting.set("qb_sync_from_date", Date.parse(date_str).strftime("%Y-%m-%dT00:00:00"))
    redirect_to admin_quickbooks_path, notice: "Fecha de sincronización actualizada."
  rescue Date::Error
    redirect_to admin_quickbooks_path, alert: "Fecha inválida."
  end

  private

  # Datos que QuickBooks no mandó y quedaron con valor de relleno: impiden liberar.
  def missing_fields(order)
    delivery = order.deliveries.first
    [
      ("cliente" if order.client.name == ProcessQuickbooksXmlJob::PLACEHOLDER_CLIENT),
      ("vendedor" if order.seller.seller_code == ProcessQuickbooksXmlJob::PLACEHOLDER_SELLER_CODE),
      ("dirección" if delivery.delivery_address.address == ProcessQuickbooksXmlJob::PLACEHOLDER_ADDRESS),
      ("productos" if order.order_items.empty?)
    ].compact
  end
end
