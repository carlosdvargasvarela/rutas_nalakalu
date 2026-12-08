require "test_helper"
require "minitest/mock"

class DeliveriesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActionView::RecordIdentifier

  setup do
    @admin = users(:one)
    @admin.update!(role: :admin, force_password_change: false)
    sign_in @admin
  end

  test "should get index" do
    get deliveries_url
    assert_response :success
  end

  test "service-case and repair filters combine with OR" do
    one, two = deliveries(:one), deliveries(:two)
    delivery_items(:one).order_item.update_columns(product: "Sofá zzsvc")
    delivery_items(:two).order_item.update_columns(product: "Silla zzrep")
    keywords = ->(kind) { {"keywords" => [kind == "service_case" ? "zzsvc" : "zzrep"]} }

    Deliveries::Vocabulary.stub(:detector_keywords, keywords) do
      both = {only_service_cases: "1", only_repair_services: "1"}
      assert_equal [one.id, two.id].sort, Delivery.filter_by_service_flags(Delivery.all, both).pluck(:id).sort
      assert_equal [one.id], Delivery.filter_by_service_flags(Delivery.all, {only_service_cases: "1"}).pluck(:id)
      assert_equal [two.id], Delivery.filter_by_service_flags(Delivery.all, {only_repair_services: "1"}).pluck(:id)

      delivery_items(:two).order_item.update_columns(product: "Silla normal")
      assert_equal [one.id], Delivery.filter_by_service_flags(Delivery.all, both).pluck(:id)
    end

    get deliveries_url(only_service_cases: "1", only_repair_services: "1")
    assert_response :success
  end

  test "filters mandados by vendor name (matched by address coordinates)" do
    vendor = Vendor.create!(name: "Maderas del Valle", vendor_addresses_attributes: [{address: "X", latitude: 9.9, longitude: -84.0}])
    va = vendor.vendor_addresses.first
    mandado, other = deliveries(:one), deliveries(:two)
    mandado.delivery_address.update_columns(latitude: va.latitude, longitude: va.longitude)
    other.delivery_address.update_columns(latitude: 10.5, longitude: -85.0) if other.delivery_address_id != mandado.delivery_address_id

    assert_equal [mandado.id], Delivery.vendor_name_cont("maderas").pluck(:id)
    assert_empty Delivery.vendor_name_cont("otro proveedor")

    get deliveries_url(q: {vendor_name_cont: "maderas"})
    assert_response :success
  end

  test "should get show" do
    get delivery_url(deliveries(:one))
    assert_response :success
  end

  test "should get reschedule_form" do
    get reschedule_form_delivery_url(deliveries(:one))
    assert_response :success
  end

  test "should get by_week" do
    get by_week_deliveries_url
    assert_response :success
  end

  test "should get service_cases" do
    get service_cases_deliveries_url
    assert_response :success
  end

  test "admin gets the map/autocomplete address form for new_internal_delivery" do
    get new_internal_delivery_deliveries_url
    assert_response :success
    assert_select "[data-controller=address-autocomplete]"
    assert_select "input[name$='[order_item_attributes][product]']"
    assert_select "textarea[name='delivery[delivery_notes]']"
  end

  test "non-admin gets only the required vendor select and product lines (no notes) for new_internal_delivery" do
    @admin.update!(role: :production_manager)
    get new_internal_delivery_deliveries_url
    assert_response :success
    assert_select "[data-controller=address-autocomplete]", false
    assert_select "select[name=vendor_address_id][required]"
    assert_select "textarea[name='delivery[delivery_notes]']", false
    assert_select "input[name='delivery[contact_name]']", false
    assert_select "input[name$='[order_item_attributes][product]']"
    assert_select "input[name='delivery[delivery_items_attributes][0][order_item_attributes][quantity]'][min='1']"
    assert_select "input[name='delivery[delivery_items_attributes][0][order_item_attributes][product]']"
  end

  test "proveeduria gets the vendor select form for new_internal_delivery" do
    @admin.update!(role: :proveeduria)
    get new_internal_delivery_deliveries_url
    assert_response :success
    assert_select "[data-controller~=vendor-address-select]"
  end

  test "index enables the tracking link button only for deliveries already in a plan" do
    with_plan = deliveries(:one)
    assert with_plan.delivery_plan_assignment.present?

    without_plan = with_plan.order.deliveries.create!(
      delivery_address: with_plan.delivery_address,
      delivery_date: with_plan.delivery_date,
      status: with_plan.status
    )
    assert_nil without_plan.delivery_plan_assignment

    get deliveries_url
    assert_response :success

    assert_select "##{dom_id(with_plan, :card_content)} button[data-controller=clipboard]:not([disabled])"
    assert_select "##{dom_id(without_plan, :card_content)} button[data-controller=clipboard][disabled]"
  end

  test "update handles a duplicate-product validation failure without crashing on _return_to_panel" do
    delivery = deliveries(:one)
    order = delivery.order
    delivery_item = delivery_items(:one)
    order_item = order_items(:one)
    other_item = order.order_items.create!(product: "Ya existe", quantity: 1, status: :in_production)

    patch delivery_url(delivery), params: {
      delivery: {
        order_id: order.id,
        delivery_address_id: delivery.delivery_address_id,
        _return_to_panel: "1",
        delivery_items_attributes: {
          "0" => {
            id: delivery_item.id,
            order_item_id: order_item.id,
            quantity_delivered: delivery_item.quantity_delivered,
            order_item_attributes: {
              id: order_item.id,
              product: other_item.product,
              quantity: order_item.quantity
            }
          }
        }
      }
    }

    assert_response :unprocessable_entity
    assert_select "body" # rendered the edit view, didn't blow up with a 500
  end

  test "update rejects a direct delivery_date change, must go through reschedule_all" do
    delivery = deliveries(:one)
    original_date = delivery.delivery_date

    patch delivery_url(delivery), params: {
      delivery: {
        order_id: delivery.order_id,
        delivery_address_id: delivery.delivery_address_id,
        delivery_date: (original_date + 3.days).to_s
      }
    }

    assert_response :unprocessable_entity
    assert_equal original_date, delivery.reload.delivery_date
  end

  test "update saves pending changes then reschedules and redirects to edit the rescheduled delivery" do
    delivery = deliveries(:one)
    original_date = delivery.delivery_date
    new_date = original_date + 5.days

    patch delivery_url(delivery), params: {
      delivery: {
        order_id: delivery.order_id,
        delivery_address_id: delivery.delivery_address_id,
        contact_name: "Nuevo contacto de prueba",
        reschedule_new_date: new_date.to_s,
        reschedule_reason: "Cliente pidió otra fecha"
      }
    }

    target_delivery = Delivery.find_by(order_id: delivery.order_id, delivery_address_id: delivery.delivery_address_id, delivery_date: new_date)
    assert_not_nil target_delivery
    assert_redirected_to edit_delivery_path(target_delivery)

    assert_equal "Nuevo contacto de prueba", delivery.reload.contact_name
    assert_equal original_date, delivery.delivery_date
  end

  test "update reschedule merges into an existing delivery for the same order/address/date" do
    delivery = deliveries(:one)
    new_date = delivery.delivery_date + 5.days
    existing_target = Delivery.create!(
      order: delivery.order,
      delivery_address: delivery.delivery_address,
      delivery_date: new_date,
      status: :scheduled
    )

    patch delivery_url(delivery), params: {
      delivery: {
        order_id: delivery.order_id,
        delivery_address_id: delivery.delivery_address_id,
        reschedule_new_date: new_date.to_s
      }
    }

    assert_redirected_to edit_delivery_path(existing_target)
    assert_equal 1, Delivery.where(order_id: delivery.order_id, delivery_address_id: delivery.delivery_address_id, delivery_date: new_date).count
  end

  test "reschedule_all merges into an existing delivery for the same order/address/date" do
    delivery = deliveries(:one)
    new_date = delivery.delivery_date + 5.days
    existing_target = Delivery.create!(
      order: delivery.order,
      delivery_address: delivery.delivery_address,
      delivery_date: new_date,
      status: :scheduled
    )

    patch reschedule_all_delivery_url(delivery), params: {new_date: new_date.to_s}

    assert_redirected_to delivery_path(existing_target)
    assert_equal 1, Delivery.where(order_id: delivery.order_id, delivery_address_id: delivery.delivery_address_id, delivery_date: new_date).count
  end

  test "map_links resolve returns coordinates from a maps url and 422 otherwise" do
    post "/map_links/resolve", params: {url: "https://maps.apple.com/?ll=9.9281,-84.0907"}, as: :json
    assert_response :success
    assert_equal({"lat" => 9.9281, "lng" => -84.0907}, JSON.parse(response.body))

    post "/map_links/resolve", params: {url: "https://evil.com/?q=9.9,-84.0"}, as: :json
    assert_response :unprocessable_entity
  end

  test "delivered delivery shows Volver a enviar and resend creates a new delivery" do
    delivery = deliveries(:one)
    delivery_items(:one).update!(status: :delivered)
    delivery.reload.update_status_based_on_items

    get delivery_url(delivery)
    assert_select "form[action=?]", resend_form_delivery_path(delivery)
    get resend_form_delivery_url(delivery)
    assert_response :success

    assert_difference "Delivery.count", 1 do
      post resend_delivery_url(delivery), params: {new_date: (Date.current + 5).to_s, reason: "Segunda flotilla", item_ids: [delivery_items(:one).id]}
    end
    assert_redirected_to delivery_path(Delivery.order(:id).last)
  end

  test "admin edits the order number from the delivery; duplicates and non-admins are rejected" do
    delivery = deliveries(:one)
    order = delivery.order

    get delivery_url(delivery)
    assert_select "form[action=?]", order_number_form_delivery_path(delivery)

    patch update_order_number_delivery_url(delivery), params: {number: " PED-NUEVO-1 "}
    assert_redirected_to delivery_path(delivery)
    assert_equal "PED-NUEVO-1", order.reload.number

    other = Order.create!(number: "PED-OTRO", client: order.client, seller: order.seller)
    patch update_order_number_delivery_url(delivery), params: {number: other.number}
    assert_equal "PED-NUEVO-1", order.reload.number

    @admin.update!(role: :logistics)
    patch update_order_number_delivery_url(delivery), params: {number: "PED-HACK"}
    assert_equal "PED-NUEVO-1", order.reload.number
  end
end
