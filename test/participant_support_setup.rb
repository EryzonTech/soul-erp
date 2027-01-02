module ParticipantSupportSetup
  extend ActiveSupport::Concern

  included do
    self.fixture_table_names = []
  end

  def create_institute(code)
    Institute.create!(name: "School #{code}", code: code, active: true, email: "#{code}@example.org",
      contact_number: "1234567890", institution_type: "School")
  end

  def create_user(role, name, institute = nil)
    User.create!(role: role, first_name: name, last_name: "Rao", institute: institute,
      email: "#{name.downcase}@example.org", password: "Password-123", active: true)
  end

  def create_student(institute, name)
    section = institute.sections.create!(name: "Class #{name}", code: name, capacity: 30)
    user = create_user(:participant, name, institute)
    user.create_participant!(institute: institute, section_id: section.id, participant_type: "student")
  end
end
