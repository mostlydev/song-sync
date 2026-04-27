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

  desc "Authorize YouTube Music browser headers. Usage: rails song_sync:ytm_setup[local]"
  task :ytm_setup, [ :user_ref ] => :environment do |_, args|
    user = SongSyncTasks.resolve_user(args[:user_ref])
    SongSyncTasks.authorize_ytm!(user: user)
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

  desc "Run sync for a user. Usage: rails song_sync:run[local,true,200]"
  task :run, [ :user_ref, :dry_run, :max_additions ] => :environment do |_, args|
    user = SongSyncTasks.resolve_user(args[:user_ref])
    SongSyncTasks.run_sync!(
      user: user,
      dry_run_arg: args[:dry_run],
      max_additions_arg: args[:max_additions]
    )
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

  def authorize_ytm!(user:)
    bundle = run_ytm_setup_script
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

  def run_sync!(user:, dry_run_arg:, max_additions_arg:)
    dry_run = dry_run_arg.to_s != "false"
    max_additions = max_additions_arg.presence&.to_i || 200

    sync_run = SyncOrchestrator.call(
      user: user,
      trigger: "manual",
      dry_run: dry_run,
      max_additions_per_run: max_additions
    )
    puts "SyncRun #{sync_run.id}: #{sync_run.status} (dry_run=#{dry_run}, max_additions=#{max_additions})"
    sync_run
  end

  def run_ytm_setup_script
    require "fileutils"
    require "json"
    require "securerandom"

    output_path = Rails.root.join("tmp/ytm_setup_#{SecureRandom.hex(8)}.json")
    python_path = ENV["YTM_PYTHON"].presence || Rails.root.join(".venv/bin/python").to_s
    script_path = Rails.root.join("bin/ytm_setup.py").to_s

    success = system(python_path, script_path, "--output", output_path.to_s)
    abort "YouTube Music setup helper failed" unless success
    abort "YouTube Music setup helper did not write #{output_path}" unless output_path.exist?

    JSON.parse(output_path.read)
  ensure
    FileUtils.rm_f(output_path) if output_path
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
end
