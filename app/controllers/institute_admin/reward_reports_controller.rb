module InstituteAdmin
  class RewardReportsController < BaseController
    include RewardReporting

    def show
      return head :forbidden unless current_institute

      load_reward_reports(institute_id: current_institute.id, filter_path: institute_admin_rewards_path)
      render "rewards/reports"
    end
  end
end
