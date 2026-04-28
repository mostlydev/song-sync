class RemoteCandidateSearch < ApplicationService
  FALLBACK_THRESHOLD = 5
  # Spotify's /v1/search silently capped at 10 results despite docs claiming 50,
  # so 10 is the lowest common denominator across services.
  DEFAULT_LIMIT = 10
  PARENTHETICAL_RE = /\s*[\(\[][^\)\]]*[\)\]]/

  def initialize(target_client:, source_payload:, limit: DEFAULT_LIMIT)
    @target_client = target_client
    @source_payload = source_payload
    @limit = limit
  end

  def call
    primary = search_with(primary_query)
    return to_payloads(primary) if primary.size >= FALLBACK_THRESHOLD

    fallback = search_with(fallback_query)
    to_payloads(primary + fallback)
  end

  private

  attr_reader :target_client, :source_payload, :limit

  def primary_query
    "#{source_payload.title} #{source_payload.artist.split(',').first}".squeeze(" ").strip
  end

  def fallback_query
    title = source_payload.title.gsub(PARENTHETICAL_RE, "").squeeze(" ").strip
    "#{title} #{source_payload.artist.split(',').first}".squeeze(" ").strip
  end

  def search_with(query)
    return [] if query.blank?

    target_client.search_tracks(query: query, limit: limit) || []
  end

  def to_payloads(hashes)
    seen = {}
    hashes.each do |hash|
      external_id = hash[:external_id]
      next if external_id.nil? || seen.key?(external_id)

      seen[external_id] = Matching::TrackPayload.new(
        service: target_client.service_name,
        external_id: external_id,
        title: hash[:title],
        artist: hash[:artist],
        album: hash[:album],
        duration_ms: hash[:duration_ms],
        isrc: hash[:isrc],
        raw: hash
      )
    end
    seen.values
  end
end
