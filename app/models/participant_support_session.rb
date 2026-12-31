class ParticipantSupportSession < ApplicationRecord
  belongs_to :admin, class_name: "User"
  belongs_to :participant
  belongs_to :institute

  def self.eligible?(admin, participant, institute)
    return false unless admin&.active_for_authentication? && institute && participant
    local_admin = admin.institute_admin? && !admin.view_only_admin? && admin.institute_id == institute.id
    return false unless admin.master_admin? || local_admin

    user = participant.user
    participant.institute_id == institute.id && !participant.deleted? && participant.active? &&
      user&.participant? && user.institute_id == institute.id && user.active_for_authentication?
  end

  def self.for_admin(admin, id)
    return unless admin && id
    find_by(admin_id: admin.id, id: id)
  end

  def authorized?(actor, admin_institute_id)
    return false if ended_at? || expires_at <= Time.current || actor.id != admin_id
    if origin == "master"
      return false unless actor.master_admin?
    elsif actor.master_admin?
      return false unless admin_institute_id == institute_id
    end

    self.class.eligible?(actor, participant, institute)
  end

  def finish!(reason)
    with_lock do
      return if ended_at?
      expired = expires_at <= Time.current
      update!(ended_at: expired ? expires_at : Time.current, end_reason: expired ? "expired" : reason)
    end
  end
end
