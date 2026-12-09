# app/controllers/delivery_plan_assignments_controller.rb
class DeliveryPlanAssignmentsController < ApplicationController
  def destroy
    assignment = DeliveryPlanAssignment.find(params[:id])
    delivery_plan = assignment.delivery_plan
    authorize assignment

    # Eliminar sin callbacks para evitar que acts_as_list haga cosas raras
    assignment.delete
    delivery = assignment.delivery
    if delivery.present?
      delivery.delivery_items.each do |item|
        unless item.cancelled? || item.delivered?
          if item.pending?
            item.update!(status: :pending)
          elsif item.confirmed? || item.in_plan?
            item.update!(status: :confirmed)
          end
        end
      end
      delivery.update_status_based_on_items
    end

    # Recargar assignments
    delivery_plan.delivery_plan_assignments.reload

    if delivery_plan.delivery_plan_assignments.empty?
      delivery_plan.destroy
      redirect_to delivery_plans_path, notice: "El plan de ruta fue eliminado porque no tenía entregas asignadas."
    else
      delivery_plan.compact_stop_orders!

      redirect_to edit_delivery_plan_path(delivery_plan), notice: "Entrega removida del plan de ruta."
    end
  end

  # Pasa paradas seleccionadas a otro plan del mismo día.
  def move
    delivery_plan = DeliveryPlan.find(params[:delivery_plan_id])
    authorize delivery_plan, :update?
    target = DeliveryPlan.find_by(id: params[:target_plan_id])
    ids = Array(params[:assignment_ids]).reject(&:blank?)

    if target.nil? || ids.empty?
      return redirect_to edit_delivery_plan_path(delivery_plan), alert: "Elige el plan destino y al menos una entrega."
    end
    authorize target, :update?

    moved = delivery_plan.move_assignments_to!(target, ids)
    notice = "Se movieron #{moved} entrega(s) al plan ##{target.id}."

    if delivery_plan.delivery_plan_assignments.reload.empty?
      delivery_plan.destroy
      redirect_to edit_delivery_plan_path(target), notice: "#{notice} El plan ##{delivery_plan.id} quedó vacío y se eliminó."
    else
      redirect_to edit_delivery_plan_path(delivery_plan), notice: notice
    end
  rescue ArgumentError => e
    redirect_to edit_delivery_plan_path(delivery_plan), alert: e.message
  end
end
