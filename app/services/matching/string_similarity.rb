module Matching
  module StringSimilarity
    module_function

    def token_similarity(a, b)
      tokens_a = tokenize(a)
      tokens_b = tokenize(b)
      return 0.0 if tokens_a.empty? || tokens_b.empty?

      jaccard = (tokens_a & tokens_b).size.to_f / (tokens_a | tokens_b).size
      containment_bonus = ordered_containment_bonus(tokens_a, tokens_b)
      [ jaccard + containment_bonus, 1.0 ].min
    end

    def artist_overlap(a, b)
      primary_a_tokens = artist_tokenize(a.to_s.split(",").first)
      tokens_b = artist_tokenize(b)
      return 0.0 if primary_a_tokens.empty? || tokens_b.empty?
      return 1.0 if primary_a_tokens.all? { |t| tokens_b.include?(t) }

      tokens_a = artist_tokenize(a)
      shared = tokens_a & tokens_b
      return 0.0 if tokens_a.empty? || tokens_b.empty?

      shared.size.to_f / [ tokens_a.size, tokens_b.size ].min
    end

    def tokenize(value)
      TrackNormalization.normalize_title(value.to_s).split(/\s+/).reject(&:empty?)
    end

    def artist_tokenize(value)
      TrackNormalization.normalize_artist(value.to_s).gsub(/[[:punct:]]/, " ").split(/\s+/).reject(&:empty?)
    end

    def ordered_containment_bonus(tokens_a, tokens_b)
      shorter, longer = [ tokens_a, tokens_b ].sort_by(&:size)
      return 0.0 if shorter.empty?

      contained = (shorter - (shorter - longer)).size == shorter.size
      contained ? 0.1 : 0.0
    end
    private_class_method :tokenize, :artist_tokenize, :ordered_containment_bonus
  end
end
