module Matching
  module FeatureExtractor
    VARIANT_PATTERNS = {
      live: /\blive\b/i,
      karaoke: /\bkaraoke\b/i,
      sped_up: /\bsped[\s-]?up\b/i,
      nightcore: /\bnightcore\b/i,
      remix: /\bremix\b/i,
      remaster: /\bremaster(?:ed)?\b/i,
      deluxe: /\bdeluxe\b/i,
      explicit: /\bexplicit\b/i,
      clean: /\bclean\b/i
    }.freeze

    DURATION_TOLERANCE_MS = 3_000

    module_function

    def call(source:, candidate:)
      delta_ms = ((source.duration_ms || 0) - (candidate.duration_ms || 0)).abs

      {
        title_similarity: StringSimilarity.token_similarity(source.title, candidate.title),
        artist_overlap: StringSimilarity.artist_overlap(source.artist, candidate.artist),
        duration_delta_ms: delta_ms,
        duration_within_3s: delta_ms <= DURATION_TOLERANCE_MS,
        variants: variants_for(candidate.title)
      }
    end

    def variants_for(title)
      VARIANT_PATTERNS.transform_values { |pattern| !!(title.to_s =~ pattern) }
    end
    private_class_method :variants_for
  end
end
