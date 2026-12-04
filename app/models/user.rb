# app/models/user.rb
class User < ApplicationRecord
  # Include default devise modules. Others available are:
  # :confirmable, :lockable, :timeoutable, :trackable and :omniauthable
  devise :database_authenticatable, :recoverable, :rememberable, :validatable, :trackable, :lockable, :registerable

  # Token de acceso para la app móvil de conductores (header X-Driver-Token)
  has_secure_token :api_token

  # Definir los roles como un enum
  enum role: {admin: 0, production_manager: 1, seller: 2, logistics: 3, driver: 4, manager: 5, proveeduria: 6}

  attr_accessor :seller_code

  validate :seller_code_presence_if_seller

  # Establecer un rol por defecto al crear un usuario
  after_initialize :set_default_role, if: :new_record?

  before_save :clear_force_password_change, if: :will_save_change_to_encrypted_password?

  def clear_force_password_change
    self.force_password_change = false if force_password_change?
  end

  # Relaciones
  has_paper_trail
  has_one :seller
  has_many :notifications, dependent: :destroy
  has_many :orders, foreign_key: :seller_id, dependent: :nullify
  has_many :delivery_plans, foreign_key: "driver_id", dependent: :destroy
  has_many :delivery_plan_assignments, through: :delivery_plans
  has_many :deliveries, through: :delivery_plan_assignments
  has_many :delivery_imports, dependent: :destroy
  has_many :delivery_item_notes, dependent: :nullify
  has_many :crew_members, dependent: :destroy

  # Metodos

  # Desactivado desde Admin → Usuarios: no puede iniciar sesión.
  def active_for_authentication? = super && active?
  def inactive_message = active? ? super : :deactivated

  def unread_notifications_count
    notifications.unread.count
  end

  def display_role
    case role
    when "admin" then "Administrador"
    when "manager" then "Gerente"
    when "production_manager" then "Producción"
    when "seller" then "Vendedor"
    when "logistics" then "Logística"
    when "driver" then "Conductor"
    when "proveeduria" then "Proveeduría"
    else role.to_s.humanize
    end
  end

  def seller_code_presence_if_seller
    if seller? && seller_code.blank? && new_record?
      errors.add(:seller_code, "debe estar presente para vendedores")
    end
  end

  def update_with_password(params, *options)
    if force_password_change?
      update(params, *options)
    else
      super
    end
  end

  def seller?
    role == "seller"
  end

  # Proveeduría tiene los mismos permisos que producción; la única diferencia
  # es la vista de creación de mandados (ver #proveeduria?, generado por el enum).
  def production_manager?
    role == "production_manager" || role == "proveeduria"
  end

  def admin?
    role == "admin"
  end

  def manager?
    role == "manager"
  end

  # El aviso de QR de entrada lo gestionan las vendedoras; solo ellas y admin lo ven.
  def sees_qr_check?
    admin? || seller?
  end

  # Proveeduría ve las mismas pantallas que admin (menos usuarios, clientes y
  # configuración), pero sin los permisos de admin para modificar.
  def sees_admin_views?
    admin? || proveeduria?
  end

  def admin_or_manager?
    admin? || manager?
  end

  accepts_nested_attributes_for :crew_members, allow_destroy: true, reject_if: proc { |attrs|
    attrs.values_at("name", "id_number").all?(&:blank?)
  }

  # Si quieres asegurar que solo drivers tengan tripulación, puedes validar:
  validate :crew_only_for_drivers

  # Ransack: permitir solo atributos seguros
  def self.ransackable_attributes(auth_object = nil)
    %w[email name role created_at updated_at]
  end

  def self.ransackable_associations(_ = nil)
    ["orders", "user", "versions"]
  end

  private

  def set_default_role
    self.role ||= :seller
  end

  def crew_only_for_drivers
    if crew_members.loaded? && crew_members.any? && role != "driver"
      errors.add(:base, "Solo los conductores pueden tener tripulación")
    end
  end
end
