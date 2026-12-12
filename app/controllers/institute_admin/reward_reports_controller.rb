module InstituteAdmin
  class RewardReportsController < BaseController
    include RewardReporting

    def show
      return head :forbidden unless current_institute

      render_reward_reports(institute_id: current_institute.id, filter_path: institute_admin_rewards_path)
    end
  end
end
