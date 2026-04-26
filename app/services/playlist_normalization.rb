class PlaylistNormalization
  def self.key_for(name)
    return "" if name.nil?

    name.to_s
        .unicode_normalize(:nfkd)
        .chars
        .reject { |char| char =~ /\p{Mn}/ }
        .join
        .downcase
        .gsub(/\s+/, " ")
        .strip
  end
end
