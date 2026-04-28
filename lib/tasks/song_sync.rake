namespace :song_sync do
  desc "Authorize a service for a user. Usage: rails song_sync:auth[local,spotify]"
  task :auth, [ :user_ref, :service ] => :environment do |_, args|
    user = SongSyncTasks.resolve_user(args[:user_ref])

    case args[:service]
    when "spotify"
      SongSyncTasks.authorize_spotify!(user: user)
    else
      abort "unknown service: #{args[:service]}"
    end
  end

  desc "Authorize YouTube Music browser headers. Usage: rails song_sync:ytm_setup[local] (opens $EDITOR) or song_sync:ytm_setup[local,/path/to/headers.txt]"
  task :ytm_setup, [ :user_ref, :headers_path ] => :environment do |_, args|
    user = SongSyncTasks.resolve_user(args[:user_ref])
    SongSyncTasks.authorize_ytm!(user: user, headers_path: args[:headers_path].presence)
  end

  desc "List playlists for a user+service. Usage: rails song_sync:list_playlists[local,spotify]"
  task :list_playlists, [ :user_ref, :service ] => :environment do |_, args|
    user = SongSyncTasks.resolve_user(args[:user_ref])
    account = user.service_accounts.find_by!(service: args[:service])
    client = SongSyncTasks.client_for(service: args[:service], service_account: account)

    client.list_playlists.each do |playlist|
      puts "#{playlist[:external_id]}\t#{playlist[:track_count].to_s.rjust(4)} tracks\t#{playlist[:name]}"
    end
  end

  desc "Canonicalize playlists/tracks for a user+service. Usage: rails song_sync:canonicalize[local,spotify]"
  task :canonicalize, [ :user_ref, :service ] => :environment do |_, args|
    user = SongSyncTasks.resolve_user(args[:user_ref])
    account = user.service_accounts.find_by!(service: args[:service])

    case args[:service]
    when "spotify"
      SpotifyCanonicalizer.call(user: user, service_account: account)
    when "ytm"
      YtmCanonicalizer.call(user: user, service_account: account)
    else
      abort "unknown service: #{args[:service]}"
    end
  end

  desc "Run sync for a user. Usage: rails song_sync:run[local,true,200,spotify,ytm]"
  task :run, [ :user_ref, :dry_run, :max_additions, :source_services, :target_services ] => :environment do |_, args|
    user = SongSyncTasks.resolve_user(args[:user_ref])
    SongSyncTasks.run_sync!(
      user: user,
      dry_run_arg: args[:dry_run],
      max_additions_arg: args[:max_additions],
      source_services_arg: args[:source_services],
      target_services_arg: args[:target_services]
    )
  end

  desc "Sync Spotify-origin likes/playlists to YouTube Music. Usage: rails song_sync:spotify_to_ytm[local,true,10]"
  task :spotify_to_ytm, [ :user_ref, :dry_run, :max_additions ] => :environment do |_, args|
    user = SongSyncTasks.resolve_user(args[:user_ref])
    SongSyncTasks.run_sync!(
      user: user,
      dry_run_arg: args[:dry_run],
      max_additions_arg: args[:max_additions],
      source_services_arg: "spotify",
      target_services_arg: "ytm"
    )
  end

  namespace :review do
    desc "List open match reviews for a user. Usage: rails song_sync:review:list[local]"
    task :list, [ :user_ref ] => :environment do |_, args|
      user = SongSyncTasks.resolve_user(args[:user_ref])
      reviews = ReviewQueue::List.call(user: user)
      SongSyncTasks.print_review_list(reviews)
    end

    desc "Show a match review by id. Usage: rails song_sync:review:show[42]"
    task :show, [ :id ] => :environment do |_, args|
      review = ReviewQueue::Show.call(id: args[:id], include_closed: true)
      abort "no match_review with id=#{args[:id]}" if review.nil?

      SongSyncTasks.print_review_detail(review)
    end

    desc "Resolve a match review. Usage: rails song_sync:review:resolve[42,yt_video_id]"
    task :resolve, [ :id, :chosen_external_id ] => :environment do |_, args|
      abort "missing review id" if args[:id].blank?
      abort "missing chosen_external_id" if args[:chosen_external_id].blank?

      review = ReviewQueue::Resolver.call(review_id: args[:id], chosen_external_id: args[:chosen_external_id])
      puts "Resolved match_review #{review.id} -> #{review.chosen_external_id}"
    rescue ReviewQueue::Resolver::AlreadyClosed, ReviewQueue::Resolver::InvalidCandidate,
           ReviewQueue::Resolver::Conflict => e
      abort e.message
    end

    desc "Reject a match review's recommended candidate. Usage: rails song_sync:review:reject[42]"
    task :reject, [ :id ] => :environment do |_, args|
      abort "missing review id" if args[:id].blank?

      review = ReviewQueue::Rejector.call(review_id: args[:id])
      puts "Rejected match_review #{review.id}"
    rescue ReviewQueue::Rejector::AlreadyClosed, ReviewQueue::Rejector::NoRecommendedCandidate => e
      abort e.message
    end
  end
end

module SongSyncTasks
  module_function

  def resolve_user(ref)
    normalized_ref = ref.presence || "local"
    normalized_ref == "local" ? User.local : User.find(normalized_ref)
  end

  def authorize_spotify!(user:)
    require "dotenv/load"

    client_id = required_env("SPOTIFY_CLIENT_ID")
    redirect_uri = required_env("SPOTIFY_REDIRECT_URI")
    auth = SpotifyAuthorization.new(client_id: client_id, redirect_uri: redirect_uri)

    puts "Visit this URL in your browser:"
    puts auth.authorize_url
    print "Paste the `code` query param from the redirect: "

    code = $stdin.gets.to_s.strip
    abort "missing authorization code" if code.blank?

    credentials = auth.exchange_code(code: code)
    account = user.service_accounts.find_or_initialize_by(service: "spotify")
    account.credentials = credentials
    account.status = "active"
    account.save!

    puts "Saved Spotify credentials for user=#{user.id}"
  end

  def authorize_ytm!(user:, headers_path: nil)
    bundle = run_ytm_setup_script(headers_path: headers_path)
    auth = YtmAuthorization.from_bundle(**bundle.symbolize_keys)
    account = user.service_accounts.find_or_initialize_by(service: "ytm")
    account.credentials = auth.fetch(:credentials)
    account.external_user_id = auth[:external_user_id]
    account.status = "active"
    account.save!

    puts "Saved YouTube Music credentials for user=#{user.id}"
  rescue YtmAuthorization::InvalidBundle => e
    abort "invalid YouTube Music auth bundle: #{e.reason}"
  end

  def run_sync!(user:, dry_run_arg:, max_additions_arg:, source_services_arg: nil, target_services_arg: nil)
    dry_run = dry_run_arg.to_s != "false"
    max_additions = parse_max_additions_arg(max_additions_arg)
    source_services = parse_services_arg(source_services_arg)
    target_services = parse_services_arg(target_services_arg)

    progress = ->(msg) { $stdout.puts("[#{Time.current.strftime('%H:%M:%S')}] #{msg}"); $stdout.flush }
    sync_run = SyncOrchestrator.call(
      user: user,
      trigger: "manual",
      dry_run: dry_run,
      max_additions_per_run: max_additions,
      source_services: source_services,
      target_services: target_services,
      progress: progress
    )
    puts "SyncRun #{sync_run.id}: #{sync_run.status} (dry_run=#{dry_run}, max_additions=#{format_max_additions(max_additions)}, " \
         "sources=#{format_services(source_services)}, targets=#{format_services(target_services)})"
    sync_run
  end

  def parse_max_additions_arg(value)
    raw = value.to_s.strip
    return 200 if raw.blank?
    return nil if %w[all unlimited none].include?(raw.downcase)

    max = Integer(raw, 10)
    abort "max_additions must be positive or `all`" unless max.positive?

    max
  rescue ArgumentError
    abort "max_additions must be a positive integer or `all`"
  end

  def format_max_additions(max_additions)
    max_additions.nil? ? "all" : max_additions
  end

  def parse_services_arg(value)
    services = value.to_s.split(",").map(&:strip).reject(&:blank?)
    return nil if services.empty? || services == [ "all" ]

    services
  end

  def format_services(services)
    services.presence&.join(",") || "all"
  end

  def run_ytm_setup_script(headers_path: nil)
    require "fileutils"
    require "json"
    require "securerandom"

    headers_file = headers_path ? Pathname.new(headers_path) : capture_ytm_headers_via_editor
    abort "YouTube Music headers file is empty: #{headers_file}" if headers_file.read.strip.empty?

    output_path = Rails.root.join("tmp/ytm_setup_#{SecureRandom.hex(8)}.json")
    python_path = ENV["YTM_PYTHON"].presence || Rails.root.join(".venv/bin/python").to_s
    script_path = Rails.root.join("bin/ytm_setup.py").to_s

    success = system(python_path, script_path, "--headers-file", headers_file.to_s, "--output", output_path.to_s)
    abort "YouTube Music setup helper failed" unless success
    abort "YouTube Music setup helper did not write #{output_path}" unless output_path.exist?

    JSON.parse(output_path.read)
  ensure
    FileUtils.rm_f(output_path) if output_path
    FileUtils.rm_f(headers_file) if headers_file && headers_path.nil?
  end

  def capture_ytm_headers_via_editor
    require "fileutils"
    require "securerandom"

    headers_file = Rails.root.join("tmp/ytm_headers_#{SecureRandom.hex(8)}.txt")
    FileUtils.mkdir_p(headers_file.dirname)
    headers_file.write(<<~TEMPLATE)
      # Paste the raw YouTube Music request headers (or the full `Copy as cURL` blob) below.
      # Lines starting with `#` are ignored.
      #
      # How to get headers:
      #   1. Open https://music.youtube.com in a signed-in browser tab.
      #   2. DevTools (Cmd-Opt-I) -> Network. Filter by "/browse".
      #   3. Click around so a POST to /youtubei/v1/browse fires.
      #   4. Right-click that request -> Copy -> Copy as cURL.
      #   5. Paste here. Save and quit (`:wq` in vim, Ctrl-X then Y in nano).
      #
      # Required headers ytmusicapi extracts: cookie, authorization, user-agent, x-goog-authuser.

    TEMPLATE

    editor = ENV["VISUAL"].presence || ENV["EDITOR"].presence || "nano"
    success = system(editor, headers_file.to_s)
    abort "editor #{editor.inspect} exited non-zero; headers not captured" unless success

    cleaned = headers_file.read.lines.reject { |l| l.start_with?("#") }.join
    headers_file.write(cleaned)
    headers_file
  end

  def client_for(service:, service_account:)
    case service
    when "spotify" then SpotifyClient.new(service_account: service_account)
    when "ytm" then YtmClient.new(service_account: service_account)
    else raise ArgumentError, "unsupported service: #{service}"
    end
  end

  def required_env(name)
    ENV[name].presence || abort("missing required env: #{name}")
  end

  def print_review_list(reviews)
    if reviews.empty?
      puts "No open reviews."
      return
    end

    reviews.each do |review|
      recommended = review.recommended_candidate || {}
      title = recommended["title"].to_s.empty? ? "(no title)" : recommended["title"]
      artist = recommended["artist"].to_s.empty? ? "(no artist)" : recommended["artist"]
      confidence = review.candidate_payload.is_a?(Hash) ? review.candidate_payload["confidence"] : nil
      method = review.candidate_payload.is_a?(Hash) ? review.candidate_payload["method"] : nil
      puts [
        review.id.to_s.rjust(5),
        review.target_service.to_s.ljust(8),
        format("%.2f", confidence.to_f),
        (method || "?").to_s.ljust(8),
        "#{title} - #{artist}"
      ].join("  ")
    end
  end

  def print_review_detail(review)
    require "json"
    puts JSON.pretty_generate(
      "id" => review.id,
      "user_id" => review.user_id,
      "status" => review.status,
      "source_service" => review.source_service,
      "source_external_id" => review.source_external_id,
      "target_service" => review.target_service,
      "chosen_external_id" => review.chosen_external_id,
      "candidate_payload" => review.candidate_payload,
      "decision_features" => review.decision_features
    )
  end
end
