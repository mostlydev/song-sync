class SyncOrchestrator < ApplicationService
  SUPPORTED_SERVICES = %w[spotify ytm].freeze

  def initialize(user:, trigger: "manual", dry_run: false, max_additions_per_run: 200, clients: {})
    @user = user
    @trigger = trigger
    @dry_run = dry_run
    @max_additions_per_run = max_additions_per_run
    @clients = clients
  end

  def call
    SyncLockManager.with_user_lock(user: @user, holder: holder_id) do
      orchestrate
    end
  end

  private

  attr_reader :user, :trigger, :dry_run, :max_additions_per_run

  def holder_id
    "sync-orchestrator-#{Process.pid}"
  end

  def orchestrate
    sync_run = SyncRun.create!(user: @user, trigger: @trigger, status: "running", started_at: Time.current)
    accounts = active_accounts
    service_records = create_service_records(sync_run, accounts)

    accounts.each do |account|
      run_one_service(sync_run: sync_run, account: account, service_record: service_records.fetch(account.service))
    end

    finalize(sync_run: sync_run, service_records: service_records.values)
    sync_run
  end

  def active_accounts
    @user.service_accounts.where(service: SUPPORTED_SERVICES).order(:service).to_a
  end

  def create_service_records(sync_run, accounts)
    accounts.each_with_object({}) do |account, hash|
      hash[account.service] = sync_run.sync_run_services.create!(service: account.service, status: "running")
    end
  end

  def run_one_service(sync_run:, account:, service_record:)
    if account.reauth_required?
      service_record.update!(status: "skipped", error_message: "service account marked reauth_required")
      return
    end

    client = client_for(account)
    unless validate(client: client, account: account)
      service_record.update!(status: "skipped", error_message: "auth validation failed")
      return
    end

    counts = canonicalize(client: client, account: account, sync_run: sync_run)
    service_record.update!(status: "success", **counts)
  rescue => e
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
    return @clients[account.service.to_sym] if @clients.key?(account.service.to_sym)

    case account.service
    when "spotify" then SpotifyClient.new(service_account: account)
    when "ytm" then YtmClient.new(service_account: account)
    else raise "unsupported service: #{account.service}"
    end
  end

  def canonicalize(client:, account:, sync_run:)
    case account.service
    when "spotify"
      SpotifyCanonicalizer.new(user: @user, service_account: account, client: client).perform_within(sync_run: sync_run)
    when "ytm"
      YtmCanonicalizer.new(user: @user, service_account: account, client: client).perform_within(sync_run: sync_run)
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
      services: service_records.map { |sr| [ sr.service, sr.status ] }.to_h
    }
    sync_run.update!(status: overall, finished_at: Time.current, summary: summary)
  end
end
