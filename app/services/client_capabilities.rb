module ClientCapabilities
  CAPABILITY_CONSTANTS = %i[
    SUPPORTS_LIKED_TRACKS
    SUPPORTS_PLAYLIST_CREATE
    SUPPORTS_BATCH_ADD
  ].freeze

  def service_name
    self.class::SERVICE
  end

  def refresh!
    true
  end

  def reauth_required?
    @service_account.reauth_required?
  end

  def supports_liked_tracks?
    self.class::SUPPORTS_LIKED_TRACKS
  end

  def supports_playlist_create?
    self.class::SUPPORTS_PLAYLIST_CREATE
  end

  def supports_batch_add?
    self.class::SUPPORTS_BATCH_ADD
  end
end
