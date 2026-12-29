class ApplicationController < ActionController::Base
  include UserTypeHelper
  include Pagy::Backend

  before_action :authenticate_user!
  before_action :configure_permitted_parameters, if: :devise_controller?

  protected

  def send_instruction_image(blob)
    response.headers["Cache-Control"] = "private, no-store"
    send_data blob.download, filename: blob.filename.to_s, type: blob.content_type, disposition: "inline"
  end

  def configure_permitted_parameters
    added_attrs = [ :username, :email, :password, :password_confirmation, :remember_me ]
    devise_parameter_sanitizer.permit :sign_up, keys: added_attrs
    devise_parameter_sanitizer.permit :sign_in, keys: [ :login, :password, :remember_me ]
    devise_parameter_sanitizer.permit :account_update, keys: added_attrs
  end

  def after_sign_in_path_for(resource)
    case resource.role
    when "master_admin"
      admin_root_path
    when "institute_admin"
      institute_admin_root_path
    when "trainer"
      trainer_portal_root_path
    when "participant"
      participant_portal_root_path
    else
      root_path
    end
  end

  def after_sign_out_path_for(resource_or_scope)
    new_user_session_path
  end
end
