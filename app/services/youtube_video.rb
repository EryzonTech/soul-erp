class YoutubeVideo
  HOSTS = %w[youtube.com www.youtube.com m.youtube.com music.youtube.com youtube-nocookie.com www.youtube-nocookie.com].freeze

  def self.embed_url(url)
    uri = URI.parse(url)
    query = URI.decode_www_form(uri.query.to_s).to_h
    id = case uri.host&.downcase
    when "youtu.be", "www.youtu.be"
      uri.path.delete_prefix("/")
    when *HOSTS
      if uri.path == "/watch"
        query["v"]
      else
        uri.path[%r{\A/(?:embed|shorts|live)/([\w-]+)/?\z}, 1]
      end
    end
    return unless id&.match?(/\A[A-Za-z0-9_-]{11}\z/)

    time = query["start"] || query["t"] || uri.fragment.to_s.delete_prefix("t=")
    seconds = start_seconds(time)
    "https://www.youtube-nocookie.com/embed/#{id}" + (seconds.positive? ? "?start=#{seconds}" : "")
  rescue URI::InvalidURIError, ArgumentError
    nil
  end

  def self.start_seconds(time)
    return time.to_i if time.match?(/\A\d{1,7}\z/)
    parts = time.match(/\A(?:(\d{1,3})h)?(?:(\d{1,3})m)?(?:(\d{1,3})s)?\z/)
    parts ? parts[1].to_i * 3600 + parts[2].to_i * 60 + parts[3].to_i : 0
  end
end
