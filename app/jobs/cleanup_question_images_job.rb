class CleanupQuestionImagesJob < ApplicationJob
  def perform
    ActiveStorage::Blob.unattached.where(created_at: ...24.hours.ago)
      .where("key LIKE ?", "#{QuestionImage::PREFIX}%").find_each(&:purge)
  end
end
