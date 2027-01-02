module Rewards
  class StaleRevision < StandardError
    def initialize(current_version_id)
      super("This record changed while you were editing. Open version #{current_version_id} before saving again.")
    end
  end
end
