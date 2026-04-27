class FakeMusicClient
  attr_reader :calls

  def initialize(service:, playlists: {}, liked: [], search_results: {})
    @service = service.to_s
    @playlists = deep_dup(playlists)
    @liked = liked.dup
    @search_results = search_results
    @calls = Hash.new { |h, k| h[k] = [] }
  end

  # ClientCapabilities surface
  def service_name = @service
  def supports_liked_tracks? = true
  def supports_playlist_create? = true
  def supports_batch_add? = true
  def validate! = true
  def refresh! = true
  def reauth_required? = false

  # Reads
  def list_playlists
    @calls[:list_playlists] << nil
    @playlists.values.map { |p| p[:meta].merge(raw: p[:meta]) }
  end

  def list_playlist_tracks(playlist_external_id:)
    @calls[:list_playlist_tracks] << playlist_external_id
    pl = @playlists[playlist_external_id]
    return [] unless pl

    pl[:tracks].map { |t| t.merge(raw: t) }
  end

  def liked_tracks
    @calls[:liked_tracks] << nil
    @liked.map { |t| t.merge(raw: t) }
  end

  def search_tracks(query:, limit: 20)
    @calls[:search_tracks] << query
    matches = @search_results.find { |needle, _| query.downcase.include?(needle.downcase) }
    Array(matches&.last).first(limit).map(&:dup)
  end

  # Writes
  def create_playlist(name:, description: nil, public: false, privacy: nil)
    @calls[:create_playlist] << { name: name, description: description, privacy: privacy, public: public }
    new_id = "#{@service}:created:#{name.downcase.gsub(/\s+/, '-')}"
    @playlists[new_id] = {
      meta: { external_id: new_id, name: name, description: description, track_count: 0, owner_id: "fake-me" },
      tracks: []
    }
    { external_id: new_id, name: name }
  end

  def add_tracks_to_playlist(playlist_external_id:, track_external_ids:)
    @calls[:add_tracks_to_playlist] << [ playlist_external_id, track_external_ids ]
    pl = @playlists[playlist_external_id] || raise("no playlist #{playlist_external_id} on #{@service}")
    track_external_ids.each do |id|
      track = lookup_track(id)
      pl[:tracks] << track if track && pl[:tracks].none? { |t| t[:external_id] == id }
    end
    pl[:meta][:track_count] = pl[:tracks].size
    { added: track_external_ids.size, duplicates: 0 }
  end

  def add_to_liked(track_external_ids:)
    @calls[:add_to_liked] << track_external_ids
    track_external_ids.each do |id|
      track = lookup_track(id)
      @liked << track if track && @liked.none? { |t| t[:external_id] == id }
    end
    { liked: track_external_ids.size }
  end

  private

  def lookup_track(external_id)
    @search_results.values.flatten.find { |t| t[:external_id] == external_id } ||
      @playlists.values.flat_map { |p| p[:tracks] }.find { |t| t[:external_id] == external_id } ||
      @liked.find { |t| t[:external_id] == external_id }
  end

  def deep_dup(playlists)
    playlists.each_with_object({}) do |(id, pl), out|
      out[id] = { meta: pl[:meta].dup, tracks: pl[:tracks].map(&:dup) }
    end
  end
end
