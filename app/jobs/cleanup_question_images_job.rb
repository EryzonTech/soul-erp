class CleanupQuestionImagesJob < ApplicationJob
  def perform
    ActiveStorage::Blob.unattached.where(created_at: ...24.hours.ago)
      .where("key LIKE ? OR key LIKE ?", "#{QuestionImage::PREFIX}%", "#{QuestionAudio::PREFIX}%")
      .find_each(&:purge)
  end
end
