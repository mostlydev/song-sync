module Matching
  module CandidateRanker
    TITLE_WEIGHT = 0.50
    ARTIST_WEIGHT = 0.25
    DURATION_WEIGHT = 0.15
    ALBUM_WEIGHT = 0.05
    RELEASE_HINT_WEIGHT = 0.05
    DURATION_WINDOW_MS = 30_000.0
    VARIANT_PENALTY = 0.25
    TOP_CANDIDATE_MARGIN = 0.08
    SUBSTITUTE_VARIANTS = %i[remaster deluxe].freeze
    PENALIZED_VARIANTS = %i[live karaoke sped_up nightcore remix].freeze

    module_function

    def rank(source:, candidates:, limit: nil)
      ranked = candidates
        .map { |candidate| scored_candidate(source, candidate) }
        .sort_by { |entry| [ -entry[:score], entry[:payload].external_id ] }

      limit ? ranked.first(limit) : ranked
    end

    def scored_candidate(source, candidate)
      features = FeatureExtractor.call(source: source, candidate: candidate)
      source_variants = FeatureExtractor.call(source: source, candidate: source)[:variants]
      components = {
        title: features[:title_similarity],
        artist: features[:artist_overlap],
        duration: duration_score(features[:duration_delta_ms]),
        album: album_score(source, candidate),
        release_hint: release_hint_score(source, candidate, features, source_variants)
      }
      penalty = variant_penalty(source_variants: source_variants, candidate_variants: features[:variants])
      score = weighted_score(components) - penalty

      {
        payload: candidate,
        score: score.clamp(0.0, 1.0),
        features: features.merge(
          components: components,
          variant_penalty: penalty,
          source_variants: source_variants
        )
      }
    end

    def weighted_score(components)
      (components[:title] * TITLE_WEIGHT) +
        (components[:artist] * ARTIST_WEIGHT) +
        (components[:duration] * DURATION_WEIGHT) +
        (components[:album] * ALBUM_WEIGHT) +
        (components[:release_hint] * RELEASE_HINT_WEIGHT)
    end

    def duration_score(delta_ms)
      return 1.0 if delta_ms.to_i <= FeatureExtractor::DURATION_TOLERANCE_MS

      (1.0 - (delta_ms.to_f / DURATION_WINDOW_MS)).clamp(0.0, 1.0)
    end

    def album_score(source, candidate)
      return 0.0 if source.album.blank? || candidate.album.blank?

      TrackNormalization.normalize_title(source.album) == TrackNormalization.normalize_title(candidate.album) ? 1.0 : 0.0
    end

    def release_hint_score(source, candidate, features, source_variants)
      return 1.0 if SUBSTITUTE_VARIANTS.any? { |variant| features.dig(:variants, variant) }
      return 1.0 if SUBSTITUTE_VARIANTS.any? { |variant| source_variants[variant] }
      return 1.0 if source.title.match?(/\b(?:19|20)\d{2}\b/)
      return 1.0 if candidate.title.match?(/\b(?:19|20)\d{2}\b/)

      0.0
    end

    def variant_penalty(source_variants:, candidate_variants:)
      PENALIZED_VARIANTS.count { |variant| candidate_variants[variant] && !source_variants[variant] } * VARIANT_PENALTY
    end
    private_class_method :scored_candidate, :weighted_score, :duration_score, :album_score, :release_hint_score,
                         :variant_penalty
  end
end
