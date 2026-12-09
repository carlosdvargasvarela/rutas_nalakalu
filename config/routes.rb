require "sidekiq/web"

Rails.application.routes.draw do
  get "qbwc/action" => "qbwc#_generate_wsdl"
  get "qbwc/qwc" => "qbwc#qwc"
  wash_out :qbwc

  # =============================================================================
  # SIDEKIQ WEB PANEL - Monitoreo de jobs en background
  # =============================================================================
  # Panel web para monitorear jobs, colas y scheduler de Sidekiq
  # Accesible en: /sidekiq

  # Panel Sidekiq solo en desarrollo (sin autenticación)
  if Rails.env.development?
    mount Sidekiq::Web => "/sidekiq"
  else
    # En producción, solo para admins autenticados
    authenticate :user, lambda { |u| u.admin? } do
      mount Sidekiq::Web => "/sidekiq"
    end
  end

  # =============================================================================
  # RUTAS DE SALUD Y PWA
  # =============================================================================
  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", :as => :rails_health_check

  # Render dynamic PWA files from app/views/pwa/*
  # Rutas PWA
  get "/manifest.json", to: "pwa#manifest", as: :pwa_manifest
  get "/service-worker.js", to: "pwa#service_worker", as: :pwa_service_worker

  # =============================================================================
  # AUTENTICACIÓN DE USUARIOS
  # =============================================================================
  # Devise routes for user authentication
  # Genera rutas como: /users/sign_in, /users/sign_up, /users/sign_out, etc.
  devise_for :users

  # =============================================================================
  # RUTAS RELACIONADAS A QUICKBOOKS
  # =============================================================================

  # =============================================================================
  # RUTA PRINCIPAL
  # =============================================================================
  # Define the root path of the application
  root "dashboard#index"

  # =============================================================================
  # DASHBOARD
  # =============================================================================
  # Panel principal con métricas y resumen
  resources :dashboard, only: [:index]

  # =============================================================================
  # ENTREGAS (DELIVERIES)
  # =============================================================================
  # Gestión completa de entregas de muebles
  post "map_links/resolve", to: "map_links#resolve"

  resources :deliveries, only: [:index, :show, :new, :create, :edit, :update] do
    collection do
      get :by_week
      get :service_cases
      get :addresses_for_client
      get :orders_for_client

      # Mandados internos
      get :new_internal_delivery
      post :create_internal_delivery

      # Movimientos de showroom
      get :new_showroom_movement
      post :create_showroom_movement

      # Casos de servicio "nuevos", globales
      get :new_service_case
      post :create_service_case

      # Servicios de reparación "nuevos", globales
      get :new_repair_service
      post :create_repair_service
    end

    member do
      patch :mark_as_delivered
      patch :confirm_all_items
      patch :unconfirm
      get :reschedule_form
      patch :reschedule_all
      get :resend_form
      post :resend
      get :order_number_form
      patch :update_order_number
      patch :update_status

      patch :approve

      get :note

      patch :archive
      patch :reopen
      get :new_service_case_for_existing
      post :create_service_case_for_existing

      get :new_repair_service_for_existing
      post :create_repair_service_for_existing

      patch :reassign_seller
      patch :take_order
      get :sala_pickup_form
      post :create_sala_pickup

      get :service_case_form
      post :create_service_case_from_workspace
      get :repair_service_form
      post :create_repair_service_from_workspace
      get :edit_products
      patch :update_products
      get :warehousing_form
      patch :start_warehousing
      patch :end_warehousing

      get :split_form
      patch :split

      patch :propagate_to_associated
    end
  end

  resources :delivery_groups, only: [:create] do
    member do
      delete :remove_member
    end
  end

  # =============================================================================
  # ITEMS DE PEDIDOS (ORDER ITEMS)
  # =============================================================================
  # Confirmación individual de items en pedidos
  resources :order_items, only: [] do
    member do
      patch :confirm
      patch :unconfirm
    end
  end

  # =============================================================================
  # ITEMS DE ENTREGA (DELIVERY ITEMS)
  # =============================================================================
  # Gestión del estado de items individuales en entregas
  resources :delivery_items do
    member do
      get :reschedule_form
      get :note_form
      get :cancel_form
      patch :confirm
      patch :mark_delivered
      patch :undo_delivered
      patch :reschedule
      patch :cancel
      patch :cancel_to_showroom
      patch :archive
      patch :unarchive
      patch :update_notes
    end
    collection do
      patch :bulk_confirm
      patch :bulk_deliver
      patch :bulk_deconfirm
      patch :bulk_cancel
      patch :bulk_cancel_to_showroom
      patch :bulk_reschedule
      patch :bulk_add_notes
      get :bulk_reschedule_form
      get :bulk_cancel_form
    end

    resources :delivery_item_notes, except: [:index, :show] do
      member do
        patch :close
        patch :reopen
      end
    end
  end

  # =============================================================================
  # PLANES DE ENTREGA (DELIVERY PLANS)
  # =============================================================================
  # Planificación semanal de rutas de entrega
  resources :delivery_plans, only: [:index, :show, :new, :create, :edit, :update, :destroy] do
    member do
      patch :add_delivery_to_plan
      patch :send_to_logistics
      patch :update_order
      patch :resync_status
    end
    resources :delivery_plan_assignments, only: [:destroy] do
      collection { patch :move }
    end
  end

  get "/tracking", to: "trackings#index", as: :tracking
  get "/tracking/:delivery_plan_id/route", to: "trackings#route", as: :tracking_route

  # =============================================================================
  # IMPORTACIÓN DE ENTREGAS
  # =============================================================================
  # Importar entregas desde archivos Excel
  resources :delivery_imports, only: [:new, :create, :show] do
    member do
      patch :update_rows    # guardar ediciones en las filas
      post :process_import  # lanzar import final
    end
    collection do
      get :template         # bajar plantilla excel
    end
  end

  # =============================================================================
  # NOTIFICACIONES
  # =============================================================================
  # Sistema de notificaciones para usuarios
  resources :notifications, only: [:index] do
    member do
      patch :mark_as_read
    end
    collection do
      patch :mark_all_as_read
      patch :mark_group_as_read
    end
  end

  # =============================================================================
  # PEDIDOS (ORDERS)
  # =============================================================================
  # Visualización y gestión de pedidos
  resources :orders, only: [:index, :show, :destroy] do
    member do
      patch :confirm_all_items_ready
    end
    resources :order_contacts, only: [:index, :create, :update, :destroy]
  end

  # =============================================================================
  # CLIENTES Y VENDEDORES
  # =============================================================================
  # Información de clientes y vendedores (solo lectura)
  resources :clients do
    resources :client_notes, only: [:create, :update, :destroy]
  end
  resources :sellers, only: [:index, :show]

  # =============================================================================
  # DIRECCIONES DE ENTREGA
  # =============================================================================
  # Creación de nuevas direcciones de entrega
  resources :delivery_addresses, only: [:create] do
    member do
      get :show, defaults: {format: :json}
    end
  end

  # =============================================================================
  # INFORMES
  # =============================================================================
  scope :reports, as: :report do
    get :deliveries_by_client, to: "reports#deliveries_by_client"
    get :deliveries_in_plan, to: "reports#deliveries_in_plan"
    get :deliveries_by_seller, to: "reports#deliveries_by_seller"
  end

  namespace :admin do
    resources :showrooms, only: [:index, :new, :create, :edit, :update, :destroy]
    resources :vendors, only: [:index, :new, :create, :edit, :update, :destroy] do
      resources :vendor_contacts, only: [:create, :update, :destroy]
    end

    resources :users, only: [:index, :new, :create, :edit, :update] do
      member do
        post :send_reset_password
        patch :unlock
        patch :toggle_notifications
        patch :toggle_active
        patch :regenerate_api_token
      end
    end

    resource :maintenance_window, only: [:show, :new, :create] do
      patch :deactivate
    end

    resource :quickbooks, only: [:show, :update]
    get "quickbooks/standby/:id/edit", to: "quickbooks#edit_standby", as: :edit_standby_quickbooks
    patch "quickbooks/standby/:id", to: "quickbooks#update_standby", as: :standby_quickbooks
    post "quickbooks/standby/:id/release", to: "quickbooks#release", as: :release_quickbooks_standby
    post "quickbooks/errors/:id/retry", to: "quickbooks#retry_error", as: :retry_quickbooks_error

    resource :deliveries_vocabulary, only: [:show, :update]
  end

  # =============================================================================
  # MODO CHOFER (Driver)
  # =============================================================================
  namespace :driver do
    # Rutas de planes de entrega
    resources :delivery_plans, only: [:index, :show] do
      collection do
        post :update_position_batch
      end

      member do
        patch :start
        patch :finish
        patch :abort
      end
    end

    # Rutas de assignments
    # Cambiamos only: [] por only: [:show] para generar el helper _path
    resources :assignments, only: [:show] do
      member do
        patch :start
        patch :complete
        patch :fail
        patch :add_note
      end
    end
  end

  get "/offline", to: "pages#offline"

  # =============================================================================
  # LOGS DE AUDITORÍA
  # =============================================================================
  resources :audit_logs, only: [:index] do
    collection do
      get :resource_history
    end
  end

  # =============================================================================
  # RUTAS DE PRODUCCIÓN
  # =============================================================================
  namespace :production do
    resources :delivery_plans, only: [:index] do
      member do
        get :loading # Vista de bitácora de carga
        post :mark_all_loaded # Marcar todo el plan como cargado
        post :close_load
        post :reopen_load
        get :checklist # Hoja imprimible
      end
    end

    resources :deliveries, only: [:show, :edit, :update] do
      collection do
        get :management
      end

      member do
        patch :approve
        patch :quick_update
        patch :confirm_all_items
        patch :reschedule_delivery
        patch :reschedule_item
        patch :mark_item_delivered
        patch :cancel_item
        post :add_product
        post :mark_all_loaded
        post :reset_load_status
      end
    end

    resources :delivery_items do
      member do
        post :mark_loaded
        post :mark_unloaded
        post :mark_missing
        get   :reschedule_form
        patch :reschedule
        patch :add_note
      end
    end
  end

  # =============================================================================
  # Ruta pública para clientes
  # =============================================================================
  get "/t/:token", to: "public_trackings#show", as: :public_tracking

  # =============================================================================
  # API V1 - Nalakalú productos
  # =============================================================================
  namespace :api do
    namespace :v1 do
      resources :deliveries, only: [:index, :show]

      namespace :driver do
        resources :delivery_plans, only: [:index, :show] do
          member do
            patch :start
            patch :finish
            patch :abort
            post  :update_position_batch
            patch :claim_tracking
          end
        end
        resources :assignments, only: [] do
          member do
            patch :start
            patch :complete
            patch :fail
            patch :add_note
          end
        end
      end
    end
  end
end
