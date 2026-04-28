require "set"

class SyncOrchestrator < ApplicationService
  SUPPORTED_SERVICES = %w[spotify ytm].freeze
  LIKED_EXTERNAL_ID = "liked"
  LIKED_NAME = "Liked Songs"

  def initialize(user:, trigger: "manual", dry_run: false, max_additions_per_run: 200, source_services: nil,
                 target_services: nil, clients: {}, progress: nil)
    @user = user
    @trigger = trigger
    @dry_run = dry_run
    @max_additions_per_run = max_additions_per_run
    @requested_source_services = normalize_service_filter(source_services)
    @requested_target_services = normalize_service_filter(target_services)
    @clients = clients
    @progress = progress || ->(_msg) { }
  end

  def call
    SyncLockManager.with_user_lock(user: @user, holder: holder_id) do
      @progress.call("→ lock acquired (user=#{@user.id})")
      orchestrate
    end
  end

  private

  attr_reader :user, :trigger, :dry_run, :max_additions_per_run, :source_services, :target_services, :progress

  def holder_id
    "sync-orchestrator-#{Process.pid}"
  end

  def orchestrate
    sync_run = nil
    accounts = scoped_accounts
    sync_run = SyncRun.create!(user: @user, trigger: @trigger, status: "running", started_at: Time.current)
    @progress.call("→ scope sources=#{source_services.join(',')} targets=#{target_services.join(',')}")
    service_records = create_service_records(sync_run, accounts)

    accounts.each do |account|
      run_one_service(sync_run: sync_run, account: account, service_record: service_records.fetch(account.service))
    end

    write_services(sync_run: sync_run, accounts: accounts, service_records: service_records)
    finalize(sync_run: sync_run, service_records: service_records.values)
    sync_run
  rescue Interrupt
    mark_interrupted!(sync_run) if sync_run
    raise
  end

  def active_accounts
    @user.service_accounts.where(service: SUPPORTED_SERVICES).order(:service).to_a
  end

  def scoped_accounts
    accounts = active_accounts
    account_services = accounts.map(&:service)
    @source_services = @requested_source_services || account_services
    @target_services = @requested_target_services || account_services

    missing = (source_services | target_services) - account_services
    raise ArgumentError, "missing service account(s): #{missing.join(', ')}" if missing.any?

    read_services = source_services | target_services
    accounts.select { |account| read_services.include?(account.service) }
  end

  def create_service_records(sync_run, accounts)
    accounts.each_with_object({}) do |account, hash|
      hash[account.service] = sync_run.sync_run_services.create!(service: account.service, status: "running")
    end
  end

  def run_one_service(sync_run:, account:, service_record:)
    if account.reauth_required?
      @progress.call("→ #{account.service}: skipped (reauth_required)")
      service_record.update!(status: "skipped", error_message: "service account marked reauth_required")
      return
    end

    client = client_for(account)
    unless validate(client: client, account: account)
      @progress.call("→ #{account.service}: skipped (auth validation failed)")
      service_record.update!(status: "skipped", error_message: "auth validation failed")
      return
    end

    @progress.call("→ #{account.service}: canonicalizing…")
    counts = canonicalize(client: client, account: account, sync_run: sync_run)
    @progress.call("→ #{account.service}: canonicalized (playlists=#{counts[:fetched_playlists_count]} fetched=#{counts[:fetched_tracks_count]} new_tracks=#{counts[:added_tracks_count]} new_playlists=#{counts[:created_playlists_count]})")
    service_record.update!(status: "success", **counts)
  rescue => e
    @progress.call("→ #{account.service}: canonicalize FAILED — #{e.message}")
    service_record.update!(status: "failure", error_message: e.message)
  end

  def validate(client:, account:)
    client.validate!
    true
  rescue StandardError
    account.update!(status: "reauth_required")
    false
  end

  def client_for(account)
    @client_instances ||= {}
    return @client_instances[account.service] if @client_instances.key?(account.service)

    return @clients[account.service.to_sym] if @clients.key?(account.service.to_sym)

    @client_instances[account.service] =
      case account.service
      when "spotify" then SpotifyClient.new(service_account: account, progress: progress)
      when "ytm" then YtmClient.new(service_account: account)
      else raise "unsupported service: #{account.service}"
      end
  end

  def canonicalize(client:, account:, sync_run:)
    case account.service
    when "spotify"
      SpotifyCanonicalizer.new(user: @user, service_account: account, client: client, progress: progress).perform_within(sync_run: sync_run)
    when "ytm"
      YtmCanonicalizer.new(user: @user, service_account: account, client: client, progress: progress).perform_within(sync_run: sync_run)
    end
  end

  def finalize(sync_run:, service_records:)
    statuses = service_records.map(&:status)
    overall =
      if statuses.all? { |s| s == "success" }
        "success"
      elsif statuses.include?("success")
        "partial_failure"
      else
        "failure"
      end

    summary = {
      services: service_records.map { |sr| [ sr.service, sr.status ] }.to_h,
      source_services: source_services,
      target_services: target_services
    }
    sync_run.update!(status: overall, finished_at: Time.current, summary: summary)
  end

  def write_services(sync_run:, accounts:, service_records:)
    @additions_by_service = Hash.new(0)
    @resolution_attempts_by_service = Hash.new(0)
    @llm_budgets_by_service = {}
    failed_sources = source_services.reject { |service| service_records.fetch(service).status == "success" }
    if failed_sources.any?
      @progress.call("→ writes skipped (source canonicalization failed: #{failed_sources.join(',')})")
      return
    end

    accounts.each do |account|
      next unless target_services.include?(account.service)

      service_record = service_records.fetch(account.service)
      next unless service_record.status == "success"

      write_one_service(sync_run: sync_run, account: account, service_record: service_record)
    end
  end

  def write_one_service(sync_run:, account:, service_record:)
    budget = llm_budget_for(account.service)
    client = client_for(account)
    total_playlists = CanonicalPlaylist.where(user: @user, sync_enabled: true).count
    @progress.call("→ #{account.service}: resolving + writing across #{total_playlists} playlist(s)…")

    index = 0
    CanonicalPlaylist.where(user: @user, sync_enabled: true).find_each do |playlist|
      index += 1
      @progress.call("    #{account.service} #{index}/#{total_playlists}: #{playlist.name} (#{playlist.canonical_tracks.count} tracks)")
      mapping, created_now = ensure_target_playlist(sync_run: sync_run, playlist: playlist, service: account.service, client: client)
      current_ids = created_now || mapping.nil? ? Set.new : current_target_canonical_track_ids(mapping: mapping, client: client)
      missing_tracks = source_missing_tracks(playlist: playlist, current_ids: current_ids)
      write_missing_tracks(sync_run: sync_run, playlist: playlist, mapping: mapping, tracks: missing_tracks,
                           service: account.service, client: client)
    end
    @progress.call("→ #{account.service}: write done (additions=#{@additions_by_service[account.service]} llm_calls=#{budget.consumed})")
    service_record.update!(llm_calls_count: budget.consumed)
  rescue => e
    @progress.call("→ #{account.service}: write FAILED — #{e.message}")
    service_record.update!(status: "failure", error_message: e.message, llm_calls_count: budget&.consumed.to_i)
  end

  def ensure_target_playlist(sync_run:, playlist:, service:, client:)
    mapping = playlist.playlist_mappings.find_by(service: service)
    return [ mapping, false ] if mapping

    if playlist.is_liked?
      mapping = PlaylistMapping.create!(
        user: @user,
        canonical_playlist: playlist,
        service: service,
        external_id: LIKED_EXTERNAL_ID,
        remote_name: LIKED_NAME
      )
      return [ mapping, false ]
    end

    unless client.supports_playlist_create?
      record_action(sync_run: sync_run, action_type: "create_playlist", service: service, playlist: playlist,
                    status: "skipped", error_message: "playlist creation unsupported")
      return [ nil, false ]
    end

    if dry_run
      record_action(sync_run: sync_run, action_type: "create_playlist", service: service, playlist: playlist,
                    status: "skipped", error_message: "dry_run")
      return [ nil, true ]
    end

    result =
      begin
        client.create_playlist(name: playlist.name, description: playlist.description, privacy: "PRIVATE")
      rescue => e
        record_action(sync_run: sync_run, action_type: "create_playlist", service: service, playlist: playlist,
                      status: "failure", error_message: e.message)
        raise
      end
    mapping = PlaylistMapping.create!(
      user: @user,
      canonical_playlist: playlist,
      service: service,
      external_id: result[:external_id] || result["external_id"],
      remote_name: result[:name] || result["name"] || playlist.name
    )
    record_action(sync_run: sync_run, action_type: "create_playlist", service: service, playlist: playlist,
                  external_id: mapping.external_id, status: "success")
    [ mapping, true ]
  end

  def current_target_canonical_track_ids(mapping:, client:)
    tracks =
      if mapping.canonical_playlist.is_liked?
        client.liked_tracks
      else
        client.list_playlist_tracks(playlist_external_id: mapping.external_id)
      end

    tracks.filter_map do |track|
      TrackMapping.find_by(service: mapping.service, external_id: track[:external_id])&.canonical_track_id
    end.to_set
  end

  def source_missing_tracks(playlist:, current_ids:)
    CanonicalTrack
      .joins(:canonical_playlist_tracks)
      .where(canonical_playlist_tracks: { canonical_playlist_id: playlist.id, source_service: source_services })
      .where.not(id: current_ids.to_a)
      .distinct
      .order(:id)
      .to_a
  end

  def write_missing_tracks(sync_run:, playlist:, mapping:, tracks:, service:, client:)
    resolved = resolve_missing_tracks(sync_run: sync_run, playlist: playlist, tracks: tracks, service: service, client: client)
    return if resolved.empty?

    if dry_run
      resolved.each do |track, external_id|
        record_action(sync_run: sync_run, action_type: "add_track", service: service, playlist: playlist, track: track,
                      external_id: external_id, status: "skipped", error_message: "dry_run")
      end
      return
    end

    if playlist.is_liked?
      write_liked_tracks(sync_run: sync_run, playlist: playlist, resolved: resolved, service: service, client: client)
    else
      raise "missing target playlist mapping for #{playlist.name}" unless mapping

      write_playlist_tracks(sync_run: sync_run, playlist: playlist, mapping: mapping, resolved: resolved,
                            service: service, client: client)
    end
  end

  def resolve_missing_tracks(sync_run:, playlist:, tracks:, service:, client:)
    resolved = []
    return resolved if dry_run_rate_limited?(service)

    tracks.each do |track|
      if dry_run && addition_cap? && @resolution_attempts_by_service[service] >= max_additions_per_run
        log_dry_run_resolution_cap_once(service)
        break
      elsif addition_cap? && @additions_by_service[service] >= max_additions_per_run
        log_addition_cap_once(service)
        record_action(sync_run: sync_run, action_type: "add_track", service: service, playlist: playlist, track: track,
                      status: "skipped", error_message: "max_additions_per_run cap reached")
        next
      end

      @resolution_attempts_by_service[service] += 1
      external_id =
        begin
          resolve_target_external_id(sync_run: sync_run, playlist: playlist, track: track, service: service, client: client)
        rescue => e
          raise unless dry_run_rate_limit_error?(e)

          mark_dry_run_rate_limited(service)
          record_action(sync_run: sync_run, action_type: "resolve_track", service: service, playlist: playlist, track: track,
                        status: "skipped", error_message: "rate_limited: #{e.message}")
          break
        end
      next if external_id.nil?

      @additions_by_service[service] += 1
      resolved << [ track, external_id ]
    end

    resolved
  end

  def resolve_target_external_id(sync_run:, playlist:, track:, service:, client:)
    existing = TrackMapping.find_by(canonical_track: track, service: service)
    return existing.external_id if existing

    result = CrossServiceMatchResolver.call(user: @user, canonical_track: track, target_service: service,
                                            target_client: client, sync_run: sync_run,
                                            llm_budget: llm_budget_for(service))
    return result.mapping.external_id if result.mapping

    record_action(sync_run: sync_run, action_type: "resolve_track", service: service, playlist: playlist, track: track,
                  status: "skipped", error_message: result.reason.to_s)
    nil
  end

  def write_playlist_tracks(sync_run:, playlist:, mapping:, resolved:, service:, client:)
    external_ids = resolved.map(&:second)
    client.add_tracks_to_playlist(playlist_external_id: mapping.external_id, track_external_ids: external_ids)
    resolved.each do |track, external_id|
      record_action(sync_run: sync_run, action_type: "add_track", service: service, playlist: playlist, track: track,
                    external_id: external_id, status: "success")
    end
  rescue => e
    resolved.each do |track, external_id|
      record_action(sync_run: sync_run, action_type: "add_track", service: service, playlist: playlist, track: track,
                    external_id: external_id, status: "failure", error_message: e.message)
    end
    raise
  end

  def write_liked_tracks(sync_run:, playlist:, resolved:, service:, client:)
    external_ids = resolved.map(&:second)
    client.add_to_liked(track_external_ids: external_ids)
    resolved.each do |track, external_id|
      record_action(sync_run: sync_run, action_type: "add_liked_track", service: service, playlist: playlist, track: track,
                    external_id: external_id, status: "success")
    end
  rescue => e
    resolved.each do |track, external_id|
      record_action(sync_run: sync_run, action_type: "add_liked_track", service: service, playlist: playlist, track: track,
                    external_id: external_id, status: "failure", error_message: e.message)
    end
    raise
  end

  def record_action(sync_run:, action_type:, service:, status:, playlist: nil, track: nil, external_id: nil, error_message: nil)
    sync_run.sync_actions.create!(
      user: @user,
      action_type: action_type,
      service: service,
      canonical_playlist: playlist,
      canonical_track: track,
      external_id: external_id,
      status: status,
      error_message: error_message
    )
  end

  def llm_budget_for(service)
    @llm_budgets_by_service ||= {}
    @llm_budgets_by_service[service] ||= LlmBudget.new(max: Rails.configuration.anthropic.max_calls_per_sync)
  end

  def log_addition_cap_once(service)
    @cap_logged_by_service ||= {}
    return if @cap_logged_by_service[service]

    @progress.call("    #{service}: max_additions_per_run=#{max_additions_per_run} reached; remaining tracks skipped without lookup")
    @cap_logged_by_service[service] = true
  end

  def log_dry_run_resolution_cap_once(service)
    @dry_run_cap_logged_by_service ||= {}
    return if @dry_run_cap_logged_by_service[service]

    @progress.call("    #{service}: dry-run lookup cap=#{max_additions_per_run} reached; remaining tracks skipped without lookup")
    @dry_run_cap_logged_by_service[service] = true
  end

  def dry_run_rate_limit_error?(error)
    dry_run && error.respond_to?(:status) && error.status.to_i == 429
  end

  def addition_cap?
    max_additions_per_run.present?
  end

  def normalize_service_filter(services)
    values = Array(services).flat_map { |service| service.to_s.split(",") }.map(&:strip).reject(&:blank?)
    return nil if values.empty? || values == [ "all" ]

    unsupported = values - SUPPORTED_SERVICES
    raise ArgumentError, "unsupported service(s): #{unsupported.join(', ')}" if unsupported.any?

    values.uniq
  end

  def dry_run_rate_limited?(service)
    @dry_run_rate_limited_by_service&.fetch(service, false)
  end

  def mark_dry_run_rate_limited(service)
    @dry_run_rate_limited_by_service ||= {}
    return if @dry_run_rate_limited_by_service[service]

    @progress.call("    #{service}: rate limited during dry-run lookup; remaining lookups skipped")
    @dry_run_rate_limited_by_service[service] = true
  end

  def mark_interrupted!(sync_run)
    now = Time.current
    sync_run.sync_run_services.where(status: "running").update_all(
      status: "failure",
      error_message: "interrupted",
      updated_at: now
    )
    sync_run.update!(status: "failure", finished_at: now, error_message: "interrupted")
  end
end
