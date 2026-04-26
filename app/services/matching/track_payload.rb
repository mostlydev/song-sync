module Matching
  class TrackPayload
    attr_reader :service, :external_id, :title, :artist, :album, :duration_ms, :isrc, :raw

    def self.from_hash(service:, hash:)
      new(
        service: service,
        external_id: value_from(hash, :external_id),
        title: value_from(hash, :title),
        artist: value_from(hash, :artist),
        album: value_from(hash, :album),
        duration_ms: value_from(hash, :duration_ms),
        isrc: value_from(hash, :isrc),
        raw: value_from(hash, :raw) || hash
      )
    end

    def initialize(service:, external_id:, title:, artist:, album: nil, duration_ms: nil, isrc: nil, raw: {})
      @service = service.to_s
      @external_id = external_id.to_s
      @title = title.to_s
      @artist = artist.to_s
      @album = album
      @duration_ms = duration_ms
      @isrc = isrc
      @raw = raw || {}
      freeze
    end

    def normalized_key
      TrackNormalization.key_for(title: title, artist: artist)
    end

    def primary_artist
      TrackNormalization.normalize_artist(artist.split(",").first)
    end

    def self.value_from(hash, key)
      hash[key] || hash[key.to_s]
    end
    private_class_method :value_from
  end
end
