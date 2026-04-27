require "rails_helper"
require "rake"

RSpec.describe "song_sync rake tasks" do
  before(:all) do
    Rails.application.load_tasks unless Rake::Task.task_defined?("song_sync:run")
  end

  after do
    %w[
      song_sync:run
      song_sync:ytm_setup
      song_sync:canonicalize
    ].each { |name| Rake::Task[name].reenable }
  end

  describe "song_sync:run" do
    it "defaults to dry-run with a 200-addition cap" do
      user = User.local
      sync_run = instance_double(SyncRun, id: 123, status: "success")

      expect(SyncOrchestrator).to receive(:call).with(
        user: user,
        trigger: "manual",
        dry_run: true,
        max_additions_per_run: 200
      ).and_return(sync_run)

      expect { Rake::Task["song_sync:run"].invoke("local") }
        .to output(/SyncRun 123: success \(dry_run=true, max_additions=200\)/).to_stdout
    end

    it "only performs live writes for literal false and forwards the cap" do
      user = User.local
      sync_run = instance_double(SyncRun, id: 124, status: "partial_failure")

      expect(SyncOrchestrator).to receive(:call).with(
        user: user,
        trigger: "manual",
        dry_run: false,
        max_additions_per_run: 5
      ).and_return(sync_run)

      expect { Rake::Task["song_sync:run"].invoke("local", "false", "5") }
        .to output(/dry_run=false, max_additions=5/).to_stdout
    end

    it "treats any dry_run value other than literal false as safe dry-run mode" do
      user = User.local
      sync_run = instance_double(SyncRun, id: 125, status: "success")

      expect(SyncOrchestrator).to receive(:call).with(
        user: user,
        trigger: "manual",
        dry_run: true,
        max_additions_per_run: 10
      ).and_return(sync_run)

      expect { Rake::Task["song_sync:run"].invoke("local", "FALSE", "10") }
        .to output(/dry_run=true, max_additions=10/).to_stdout
    end
  end

  describe "song_sync:ytm_setup" do
    it "runs the setup helper, validates the bundle, and stores encrypted YTM credentials" do
      user = create(:user)
      bundle = {
        "auth_type" => "browser",
        "auth_json" => { "cookie" => "SID=fake" }.to_json,
        "headers_raw" => "cookie: SID=fake"
      }
      credentials = bundle.merge("validated" => true)

      allow(SongSyncTasks).to receive(:run_ytm_setup_script).and_return(bundle)
      expect(YtmAuthorization).to receive(:from_bundle).with(
        auth_type: "browser",
        auth_json: bundle.fetch("auth_json"),
        headers_raw: bundle.fetch("headers_raw")
      ).and_return(credentials: credentials, external_user_id: "UCfixture")

      expect { Rake::Task["song_sync:ytm_setup"].invoke(user.id.to_s) }
        .to output(/Saved YouTube Music credentials/).to_stdout

      account = user.service_accounts.find_by!(service: "ytm")
      expect(account.credentials).to eq(credentials)
      expect(account.external_user_id).to eq("UCfixture")
      expect(account.status).to eq("active")
    end
  end

  describe "song_sync:canonicalize" do
    it "dispatches YouTube Music canonicalization" do
      user = create(:user)
      account = create(:service_account, user: user, service: "ytm", credentials: { fixture: true })

      expect(YtmCanonicalizer).to receive(:call).with(user: user, service_account: account)

      Rake::Task["song_sync:canonicalize"].invoke(user.id.to_s, "ytm")
    end
  end
end
