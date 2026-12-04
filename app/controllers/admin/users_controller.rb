# app/controllers/admin/users_controller.rb
class Admin::UsersController < ApplicationController
  before_action :authenticate_user!
  before_action :require_admin!
  before_action :set_user, only: [ :edit, :update, :send_reset_password, :unlock, :toggle_notifications, :toggle_active, :regenerate_api_token ]

  def index
    authorize User
    @users = User.order(:name)
  end

  def new
    authorize User
    @user = User.new
    # Si quieres preconstruir un miembro cuando el rol se seleccione por JS, lo hacemos en la vista con Stimulus.
  end

  def create
    authorize User
    @user = User.new(user_params.except(:seller_code))
    @user.seller_code = user_params[:seller_code]
    # Sin contraseña escrita: clave temporal (y su confirmación) para que el usuario la cambie por correo
    @user.password = @user.password_confirmation = "Nalakalu.01" if @user.password.blank?

    User.transaction do
      if @user.save!
        if @user.seller? && user_params[:seller_code].present?
          Seller.create!(user: @user, name: @user.name, seller_code: user_params[:seller_code])
        end
      end
    end

    # Fuera de la transacción: un buzón inexistente no debe impedir crear el usuario
    begin
      @user.send_reset_password_instructions
      redirect_to admin_users_path, notice: "Usuario creado y correo enviado para establecer contraseña."
    rescue Net::SMTPError => e
      redirect_to admin_users_path, alert: "Usuario creado, pero no se pudo enviar el correo a #{@user.email} (#{e.message.lines.first.strip})."
    end
  rescue ActiveRecord::RecordInvalid => e
    render :new, status: :unprocessable_entity
  end

  def edit
    authorize User
    @user.crew_members.build if @user.driver? && @user.crew_members.empty?
  end

  def update
    authorize User
    attrs = user_params
    if attrs[:password].blank? && attrs[:password_confirmation].blank?
      attrs = attrs.except(:password, :password_confirmation)
    end

    if @user.update(attrs)
      if @user.seller? && @user.seller.blank? && user_params[:seller_code].present?
        Seller.find_or_create_by!(user: @user) do |s|
          s.name = @user.name
          s.seller_code = user_params[:seller_code]
        end
      end
      redirect_to admin_users_path, notice: "Usuario actualizado."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def send_reset_password
    @user.send_reset_password_instructions
    redirect_to admin_users_path, notice: "Correo de acceso reenviado a #{@user.email}"
  end

  def unlock
    @user.unlock_access! if @user.access_locked?
    redirect_to admin_users_path, notice: "Usuario desbloqueado"
  end

  def toggle_notifications
    @user.update!(send_notifications: !@user.send_notifications)
    status = @user.send_notifications? ? "activadas" : "desactivadas"
    redirect_to admin_users_path, notice: "Notificaciones #{status} para #{@user.name}"
  end

  def toggle_active
    authorize @user, :update?
    return redirect_to admin_users_path, alert: "No puede desactivar su propio usuario." if @user == current_user
    @user.update!(active: !@user.active?)
    redirect_to admin_users_path, notice: "#{@user.name} #{@user.active? ? "reactivado" : "desactivado"}."
  end

  def regenerate_api_token
    authorize @user, :update?
    @user.regenerate_api_token
    redirect_to edit_admin_user_path(@user), notice: "Token generado para #{@user.name}. La app móvil deberá volver a iniciar sesión con el nuevo token."
  end

  private

  def set_user
    @user = User.find(params[:id])
  end

  # Permitir crew_members_attributes
  def user_params
    params.require(:user).permit(
      :name, :email, :role, :seller_code, :send_notifications,
      :password, :password_confirmation, # por si editas credenciales
      crew_members_attributes: [ :id, :name, :id_number, :_destroy ]
    )
  end

  def require_admin!
    redirect_to root_path, alert: "No autorizado" unless current_user.admin? || current_user.manager?
  end
end