class TrackNormalization
  REMASTER_RE = /\s*[\(\[][^\(\[\)\]]*(remaster|remastered|deluxe|expanded|anniversary|version|edition|mono|stereo|clean|explicit)[^\(\[\)\]]*[\)\]]/i
  FEAT_RE = /\s*[\(\[](?:feat\.?|featuring)\s[^\)\]]*[\)\]]/i

  def self.normalize_title(title)
    title.to_s
      .unicode_normalize(:nfkd)
      .chars
      .reject { |char| char.match?(/\p{Mn}/) }
      .join
      .gsub(REMASTER_RE, "")
      .gsub(FEAT_RE, "")
      .downcase
      .strip
      .squeeze(" ")
  end

  def self.normalize_artist(artist)
    artist.to_s
      .unicode_normalize(:nfkd)
      .chars
      .reject { |char| char.match?(/\p{Mn}/) }
      .join
      .downcase
      .strip
      .squeeze(" ")
  end

  def self.key_for(title:, artist:)
    "#{normalize_title(title)}|#{normalize_artist(artist)}"
  end
end
