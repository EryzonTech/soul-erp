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

  def send_instruction_audio(blob)
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["Accept-Ranges"] = "bytes"
    total = blob.byte_size
    range_header = request.headers["Range"].to_s

    if (match = range_header.match(/\Abytes=(\d*)-(\d*)\z/)) && (match[1].present? || match[2].present?)
      start_byte = match[1].present? ? match[1].to_i : [ total - match[2].to_i, 0 ].max
      end_byte = match[2].present? && match[1].present? ? [ match[2].to_i, total - 1 ].min : total - 1

      if total.zero? || start_byte > end_byte || start_byte >= total
        response.headers["Content-Range"] = "bytes */#{total}"
        return head :range_not_satisfiable
      end

      chunk = blob.download.byteslice(start_byte, end_byte - start_byte + 1)
      response.headers["Content-Range"] = "bytes #{start_byte}-#{end_byte}/#{total}"
      send_data chunk, filename: blob.filename.to_s, type: blob.content_type, disposition: "inline", status: :partial_content
    else
      send_data blob.download, filename: blob.filename.to_s, type: blob.content_type, disposition: "inline"
    end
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
