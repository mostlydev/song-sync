require "rails_helper"

RSpec.describe PlaylistMapping, type: :model do
  let(:user) { create(:user) }
  let(:playlist) { create(:canonical_playlist, user: user) }

  it "uniques on (canonical_playlist, service)" do
    PlaylistMapping.create!(user: user, canonical_playlist: playlist, service: "spotify", external_id: "sp:1")
    expect {
      PlaylistMapping.create!(user: user, canonical_playlist: playlist, service: "spotify", external_id: "sp:2")
    }.to raise_error { |e| expect(e).to be_a(ActiveRecord::RecordNotUnique).or be_a(ActiveRecord::RecordInvalid) }
  end

  it "uniques on (user, service, external_id)" do
    PlaylistMapping.create!(user: user, canonical_playlist: playlist, service: "spotify", external_id: "sp:1")
    other = create(:canonical_playlist, user: user)
    expect {
      PlaylistMapping.create!(user: user, canonical_playlist: other, service: "spotify", external_id: "sp:1")
    }.to raise_error { |e| expect(e).to be_a(ActiveRecord::RecordNotUnique).or be_a(ActiveRecord::RecordInvalid) }
  end
end
