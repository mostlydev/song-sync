require "rails_helper"

RSpec.describe CanonicalPlaylist, type: :model do
  let(:user) { create(:user) }

  it "is valid with user and name" do
    expect(build(:canonical_playlist, user: user)).to be_valid
  end

  it "has a unique is_liked=true per user" do
    create(:canonical_playlist, user: user, is_liked: true, name: "Liked")
    expect {
      create(:canonical_playlist, user: user, is_liked: true, name: "Liked 2")
    }.to raise_error { |e| expect(e).to be_a(ActiveRecord::RecordNotUnique).or be_a(ActiveRecord::RecordInvalid) }
  end
end
