module Admin
  module Rewards
    class ReportsController < Admin::BaseController
      include RewardReporting

      def show
        institute_id = Integer(params[:institute_id].to_s, exception: false)
        load_reward_reports(institute_id: institute_id, filter_path: admin_rewards_reports_path)
        render "rewards/reports"
      end
    end
  end
end
