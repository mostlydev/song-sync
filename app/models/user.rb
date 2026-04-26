class User < ApplicationRecord
  validates :email, presence: true, uniqueness: true

  def self.local
    find_or_create_by!(email: "local@song-sync.invalid") { |user| user.local_only = true }
  end
end
