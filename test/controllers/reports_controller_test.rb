require "test_helper"
require "roo"

class ReportsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @admin = users(:one)
    @admin.update!(role: :admin, force_password_change: false)
    sign_in @admin
  end

  # El xlsx viene como binario en response.body: lo escribimos a un tmpfile
  # y lo leemos con Roo (igual que RouteExcelImportService) para poder
  # aserter sobre el contenido real de las celdas en vez del blob crudo.
  def xlsx_rows
    file = Tempfile.new(["report", ".xlsx"])
    file.binmode
    file.write(response.body)
    file.close
    sheet = Roo::Spreadsheet.open(file.path)
    (1..sheet.last_row).map { |r| sheet.row(r) }
  ensure
    file&.unlink
  end

  test "deliveries_by_client is only for admin and manager" do
    sign_out @admin
    seller = users(:one)
    seller.update!(role: :seller, force_password_change: false)
    sign_in seller
    get report_deliveries_by_client_path
    assert_redirected_to root_path
    assert_equal "No tienes permiso para realizar esta acción.", flash[:alert]
  end

  test "deliveries_in_plan only includes deliveries assigned to a plan" do
    assigned = delivery_plan_assignments(:one).delivery
    assigned.order.update_columns(number: "PED-ASSIGNED-1")

    unassigned = deliveries(:two)
    unassigned.order.update_columns(number: "PED-UNASSIGNED-1")
    DeliveryPlanAssignment.where(delivery_id: unassigned.id).delete_all

    get report_deliveries_in_plan_url(format: :xlsx)
    assert_response :success

    rows = xlsx_rows.flatten.compact.join(" ")
    assert_match "PED-ASSIGNED-1", rows
    refute_match "PED-UNASSIGNED-1", rows
  end

  test "deliveries_in_plan shows a visible note for rescheduled and cancelled deliveries" do
    delivery = delivery_plan_assignments(:one).delivery
    delivery.update_columns(status: Delivery.statuses[:cancelled], delivery_notes: "Cliente pidió cancelar")

    get report_deliveries_in_plan_url(format: :xlsx)
    assert_response :success

    rows = xlsx_rows.flatten.compact.join(" ")
    assert_match "CANCELADA", rows
    assert_match "Cliente pidió cancelar", rows
  end

  test "deliveries_in_plan respects the q ransack filters used by the deliveries index" do
    assigned = delivery_plan_assignments(:one).delivery

    get report_deliveries_in_plan_url(format: :xlsx, q: {order_number_cont: "NO-SUCH-ORDER-XYZ"})
    assert_response :success

    rows = xlsx_rows.flatten.compact.join(" ")
    refute_match assigned.order.number, rows
  end

  test "deliveries_by_seller: daily count per seller plus one sheet per seller, without delivered ones" do
    pending, done = deliveries(:one), deliveries(:two)
    pending.order.update_columns(number: "PED-PEND-1")
    done.order.update_columns(number: "PED-DONE-1")
    done.update_columns(status: Delivery.statuses[:delivered])
    pending.delivery_address.update_columns(province: "Heredia", canton: "Belén", district: "La Ribera")

    get report_deliveries_by_seller_url(format: :xlsx)
    assert_response :success

    file = Tempfile.new(["report", ".xlsx"]).tap { |f| f.binmode; f.write(response.body); f.close }
    book = Roo::Spreadsheet.open(file.path)
    assert_equal "Entregas por día", book.sheets.first
    seller_sheet = book.sheet(pending.order.seller.name.first(31))
    cells = (1..seller_sheet.last_row).flat_map { |r| seller_sheet.row(r) }.compact.map(&:to_s)
    assert_includes cells, "PED-PEND-1"
    assert_includes cells, "La Ribera"
    refute_includes book.sheets.flat_map { |n| s = book.sheet(n); (1..s.last_row).flat_map { |r| s.row(r) } }.map(&:to_s), "PED-DONE-1"
  ensure
    file&.unlink
  end

  test "deliveries_by_seller with detalle lists one row per valid product line" do
    delivery = deliveries(:one)
    get report_deliveries_by_seller_url(format: :xlsx, detalle: 1)
    assert_response :success

    file = Tempfile.new(["report", ".xlsx"]).tap { |f| f.binmode; f.write(response.body); f.close }
    sheet = Roo::Spreadsheet.open(file.path).sheet(delivery.order.seller.name.first(31))
    assert_equal "Producto", sheet.row(1)[3]
    products = (2..sheet.last_row).map { |r| sheet.row(r)[3] }
    expected = delivery.delivery_items.reject { |i| %w[delivered rescheduled cancelled archived failed].include?(i.status) }
    expected.each { |i| assert_includes products, i.order_item.product }
  ensure
    file&.unlink
  end
end

