require "json"
require "open3"
require "timeout"

class YtmHelperRunner
  class HelperError < StandardError
    attr_reader :payload, :stderr

    def initialize(payload:, stderr: nil)
      @payload = payload
      @stderr = stderr.to_s
      super(message_for(payload: payload, stderr: stderr))
    end

    private

    def message_for(payload:, stderr:)
      code = payload["error"] || "helper_failed"
      detail = payload["message"] || stderr.presence
      [ "YTM helper #{code}", detail ].compact.join(": ")
    end
  end

  class TimeoutError < StandardError; end

  DEFAULT_TIMEOUT = 30

  def self.call(command:, args: {}, auth: {}, timeout: DEFAULT_TIMEOUT)
    new(timeout: timeout).call(command: command, args: args, auth: auth)
  end

  def initialize(
    python_path: Rails.root.join(".venv/bin/python").to_s,
    helper_path: Rails.root.join("bin/ytm_helper.py").to_s,
    timeout: DEFAULT_TIMEOUT
  )
    @python_path = python_path
    @helper_path = helper_path
    @timeout = timeout
  end

  def call(command:, args: {}, auth: {})
    stdout, stderr, status = run_helper(envelope_for(command: command, args: args, auth: auth))
    payload = parse_stdout(stdout)

    raise HelperError.new(payload: invalid_json_payload(stdout), stderr: stderr) if status.success? && payload.nil?
    return payload if status.success?

    raise HelperError.new(payload: payload || fallback_payload(stderr), stderr: stderr)
  end

  private

  attr_reader :python_path, :helper_path, :timeout

  def envelope_for(command:, args:, auth:)
    {
      command: command.to_s,
      auth: auth || {},
      args: args || {}
    }.to_json
  end

  def run_helper(stdin_json)
    stdin = stdout = stderr = wait_thread = nil

    Timeout.timeout(timeout) do
      stdin, stdout, stderr, wait_thread = Open3.popen3(python_path, helper_path)
      stdin.write(stdin_json)
      stdin.close
      [ stdout.read, stderr.read, wait_thread.value ]
    end
  rescue Timeout::Error
    terminate(wait_thread)
    raise TimeoutError, "YTM helper timed out after #{timeout}s"
  ensure
    [ stdin, stdout, stderr ].compact.each { |io| io.close unless io.closed? }
  end

  def parse_stdout(stdout)
    JSON.parse(stdout)
  rescue JSON::ParserError
    nil
  end

  def fallback_payload(stderr)
    {
      "error" => "helper_failed",
      "stderr" => stderr.to_s
    }
  end

  def invalid_json_payload(stdout)
    {
      "error" => "invalid_json",
      "stdout" => stdout.to_s
    }
  end

  def terminate(wait_thread)
    return unless wait_thread&.alive?

    Process.kill("TERM", wait_thread.pid)
    return if wait_thread.join(1)

    Process.kill("KILL", wait_thread.pid)
  rescue Errno::ESRCH
    nil
  end
end
