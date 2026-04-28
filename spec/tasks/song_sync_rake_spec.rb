require "rails_helper"
require "rake"

RSpec.describe "song_sync rake tasks" do
  before(:all) do
    Rails.application.load_tasks unless Rake::Task.task_defined?("song_sync:run")
  end

  after do
    %w[
      song_sync:run
      song_sync:spotify_to_ytm
      song_sync:ytm_setup
      song_sync:canonicalize
      song_sync:review:list
      song_sync:review:reject
      song_sync:review:resolve
      song_sync:review:show
    ].each { |name| Rake::Task[name].reenable }
  end

  describe "song_sync:run" do
    it "defaults to dry-run with a 200-addition cap" do
      user = User.local
      sync_run = instance_double(SyncRun, id: 123, status: "success")

      expect(SyncOrchestrator).to receive(:call).with(
        hash_including(user: user, trigger: "manual", dry_run: true, max_additions_per_run: 200)
      ).and_return(sync_run)

      expect { Rake::Task["song_sync:run"].invoke("local") }
        .to output(/SyncRun 123: success \(dry_run=true, max_additions=200, sources=all, targets=all\)/).to_stdout
    end

    it "only performs live writes for literal false and forwards the cap" do
      user = User.local
      sync_run = instance_double(SyncRun, id: 124, status: "partial_failure")

      expect(SyncOrchestrator).to receive(:call).with(
        hash_including(user: user, trigger: "manual", dry_run: false, max_additions_per_run: 5)
      ).and_return(sync_run)

      expect { Rake::Task["song_sync:run"].invoke("local", "false", "5") }
        .to output(/dry_run=false, max_additions=5, sources=all, targets=all/).to_stdout
    end

    it "treats any dry_run value other than literal false as safe dry-run mode" do
      user = User.local
      sync_run = instance_double(SyncRun, id: 125, status: "success")

      expect(SyncOrchestrator).to receive(:call).with(
        hash_including(user: user, trigger: "manual", dry_run: true, max_additions_per_run: 10)
      ).and_return(sync_run)

      expect { Rake::Task["song_sync:run"].invoke("local", "FALSE", "10") }
        .to output(/dry_run=true, max_additions=10, sources=all, targets=all/).to_stdout
    end

    it "forwards source and target service filters" do
      user = User.local
      sync_run = instance_double(SyncRun, id: 126, status: "success")

      expect(SyncOrchestrator).to receive(:call).with(
        hash_including(
          user: user,
          trigger: "manual",
          dry_run: false,
          max_additions_per_run: 10,
          source_services: [ "spotify" ],
          target_services: [ "ytm" ]
        )
      ).and_return(sync_run)

      expect { Rake::Task["song_sync:run"].invoke("local", "false", "10", "spotify", "ytm") }
        .to output(/dry_run=false, max_additions=10, sources=spotify, targets=ytm/).to_stdout
    end

    it "accepts all as an uncapped run" do
      user = User.local
      sync_run = instance_double(SyncRun, id: 129, status: "success")

      expect(SyncOrchestrator).to receive(:call).with(
        hash_including(user: user, trigger: "manual", dry_run: false, max_additions_per_run: nil)
      ).and_return(sync_run)

      expect { Rake::Task["song_sync:run"].invoke("local", "false", "all", "spotify", "ytm") }
        .to output(/dry_run=false, max_additions=all, sources=spotify, targets=ytm/).to_stdout
    end
  end

  describe "song_sync:spotify_to_ytm" do
    it "runs a Spotify-source to YTM-target sync with the same safe defaults" do
      user = User.local
      sync_run = instance_double(SyncRun, id: 127, status: "success")

      expect(SyncOrchestrator).to receive(:call).with(
        hash_including(
          user: user,
          trigger: "manual",
          dry_run: true,
          max_additions_per_run: 200,
          source_services: [ "spotify" ],
          target_services: [ "ytm" ]
        )
      ).and_return(sync_run)

      expect { Rake::Task["song_sync:spotify_to_ytm"].invoke("local") }
        .to output(/SyncRun 127: success \(dry_run=true, max_additions=200, sources=spotify, targets=ytm\)/).to_stdout
    end

    it "forwards explicit live mode and cap" do
      user = User.local
      sync_run = instance_double(SyncRun, id: 128, status: "success")

      expect(SyncOrchestrator).to receive(:call).with(
        hash_including(
          user: user,
          trigger: "manual",
          dry_run: false,
          max_additions_per_run: 10,
          source_services: [ "spotify" ],
          target_services: [ "ytm" ]
        )
      ).and_return(sync_run)

      expect { Rake::Task["song_sync:spotify_to_ytm"].invoke("local", "false", "10") }
        .to output(/dry_run=false, max_additions=10, sources=spotify, targets=ytm/).to_stdout
    end

    it "supports uncapped Spotify to YTM syncs" do
      user = User.local
      sync_run = instance_double(SyncRun, id: 130, status: "success")

      expect(SyncOrchestrator).to receive(:call).with(
        hash_including(
          user: user,
          trigger: "manual",
          dry_run: false,
          max_additions_per_run: nil,
          source_services: [ "spotify" ],
          target_services: [ "ytm" ]
        )
      ).and_return(sync_run)

      expect { Rake::Task["song_sync:spotify_to_ytm"].invoke("local", "false", "all") }
        .to output(/dry_run=false, max_additions=all, sources=spotify, targets=ytm/).to_stdout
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

      allow(SongSyncTasks).to receive(:run_ytm_setup_script).with(headers_path: nil).and_return(bundle)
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

    it "accepts a pre-prepared headers file path and skips the editor" do
      user = create(:user)
      headers_path = "/tmp/ytm-headers-spec.txt"
      bundle = {
        "auth_type" => "browser",
        "auth_json" => { "cookie" => "SID=fake" }.to_json,
        "headers_raw" => "cookie: SID=fake"
      }
      credentials = bundle.merge("validated" => true)

      allow(SongSyncTasks).to receive(:run_ytm_setup_script).with(headers_path: headers_path).and_return(bundle)
      allow(YtmAuthorization).to receive(:from_bundle).and_return(credentials: credentials, external_user_id: "UCfixture")

      expect { Rake::Task["song_sync:ytm_setup"].invoke(user.id.to_s, headers_path) }
        .to output(/Saved YouTube Music credentials/).to_stdout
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

  describe "song_sync:review:list" do
    let(:user) { User.local }

    it "prints id, target, confidence, method, and recommended title/artist for open reviews" do
      MatchReview.create!(
        user: user,
        source_service: "canonical",
        source_external_id: "1",
        target_service: "ytm",
        candidate_payload: {
          "candidates" => [ { "external_id" => "yt1", "title" => "Wonderwall", "artist" => "Oasis" } ],
          "recommended_candidate_id" => "yt1",
          "confidence" => 0.83,
          "method" => "llm"
        },
        status: "open"
      )

      output = capture_stdout { Rake::Task["song_sync:review:list"].invoke("local") }

      expect(output).to match(/ytm/)
      expect(output).to match(/0\.83/)
      expect(output).to match(/llm/)
      expect(output).to include("Wonderwall - Oasis")
    end

    it "prints a friendly message when there are no open reviews" do
      output = capture_stdout { Rake::Task["song_sync:review:list"].invoke("local") }
      expect(output).to match(/No open reviews/)
    end
  end

  describe "song_sync:review:show" do
    let(:user) { User.local }

    it "prints a JSON dump of the review including decision_features" do
      review = MatchReview.create!(
        user: user,
        source_service: "canonical",
        source_external_id: "1",
        target_service: "ytm",
        candidate_payload: { "candidates" => [], "recommended_candidate_id" => nil },
        decision_features: { "skipped_reason" => "budget_exhausted" },
        status: "open"
      )

      output = capture_stdout { Rake::Task["song_sync:review:show"].invoke(review.id.to_s) }

      expect(output).to include("\"id\": #{review.id}")
      expect(output).to include("\"status\": \"open\"")
      expect(output).to include("\"skipped_reason\": \"budget_exhausted\"")
    end

    it "aborts with a clear message when the id is unknown" do
      expect { Rake::Task["song_sync:review:show"].invoke("999999") }
        .to raise_error(SystemExit)
    end
  end

  describe "song_sync:review:resolve" do
    let(:user) { User.local }

    it "resolves a review and prints a friendly success message" do
      track = create(:canonical_track, title: "Wonderwall", artist: "Oasis")
      review = MatchReview.create!(
        user: user,
        source_service: "canonical",
        source_external_id: track.id.to_s,
        target_service: "ytm",
        candidate_payload: { "candidates" => [ { "external_id" => "yt1", "title" => "Wonderwall" } ] },
        status: "open"
      )

      output = capture_stdout { Rake::Task["song_sync:review:resolve"].invoke(review.id.to_s, "yt1") }

      expect(output).to include("Resolved match_review #{review.id}")
      expect(review.reload.status).to eq("resolved")
      expect(TrackMapping.where(canonical_track: track, service: "ytm", external_id: "yt1")).to exist
    end

    it "aborts when the review cannot be resolved" do
      track = create(:canonical_track, title: "Wonderwall", artist: "Oasis")
      review = MatchReview.create!(
        user: user,
        source_service: "canonical",
        source_external_id: track.id.to_s,
        target_service: "ytm",
        candidate_payload: { "candidates" => [ { "external_id" => "yt1" } ] },
        status: "open"
      )

      expect { Rake::Task["song_sync:review:resolve"].invoke(review.id.to_s, "missing") }
        .to raise_error(SystemExit)
    end
  end

  describe "song_sync:review:reject" do
    let(:user) { User.local }

    it "rejects a review and prints a friendly success message" do
      track = create(:canonical_track, title: "Wonderwall", artist: "Oasis")
      review = MatchReview.create!(
        user: user,
        source_service: "canonical",
        source_external_id: track.id.to_s,
        target_service: "ytm",
        candidate_payload: {
          "candidates" => [ { "external_id" => "yt1", "title" => "Wonderwall", "artist" => "Oasis" } ],
          "recommended_candidate_id" => "yt1"
        },
        status: "open"
      )

      output = capture_stdout { Rake::Task["song_sync:review:reject"].invoke(review.id.to_s) }

      expect(output).to include("Rejected match_review #{review.id}")
      expect(review.reload.status).to eq("rejected")
    end

    it "aborts when the review cannot be rejected" do
      track = create(:canonical_track, title: "Wonderwall", artist: "Oasis")
      review = MatchReview.create!(
        user: user,
        source_service: "canonical",
        source_external_id: track.id.to_s,
        target_service: "ytm",
        candidate_payload: { "candidates" => [], "recommended_candidate_id" => nil },
        status: "open"
      )

      expect { Rake::Task["song_sync:review:reject"].invoke(review.id.to_s) }
        .to raise_error(SystemExit)
    end
  end

  def capture_stdout
    original = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original
  end
end
