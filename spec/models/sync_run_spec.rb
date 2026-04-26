require "rails_helper"

RSpec.describe SyncRun, type: :model do
  let(:user) { create(:user) }

  it "creates a run with services and actions" do
    run = SyncRun.create!(user: user, trigger: "manual", status: "running", started_at: Time.current)
    run.sync_run_services.create!(service: "spotify", status: "running")
    run.sync_actions.create!(user: user, action_type: "fetch_playlists", service: "spotify", status: "success")
    expect(run.sync_run_services.count).to eq(1)
    expect(run.sync_actions.count).to eq(1)
  end
end
