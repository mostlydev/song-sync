require "rails_helper"

RSpec.describe YtmHelperRunner do
  let(:tmp_dir) { Rails.root.join("tmp/spec/ytm_helper_runner") }
  let(:helper_path) { tmp_dir.join("fake_helper.sh") }

  before do
    FileUtils.rm_rf(tmp_dir)
    FileUtils.mkdir_p(tmp_dir)
  end

  after do
    FileUtils.rm_rf(tmp_dir)
  end

  describe ".call" do
    it "uses the project venv Python helper by default" do
      expect do
        described_class.call(command: "no_such_command", auth: {}, args: {})
      end.to raise_error(described_class::HelperError) { |error|
        expect(error.payload).to include("error" => "unknown_command", "command" => "no_such_command")
      }
    end
  end

  describe "#call" do
    it "writes the JSON envelope to stdin and parses stdout JSON" do
      stdin_capture = tmp_dir.join("stdin.json")
      write_helper <<~SH
        #!/bin/sh
        cat > #{stdin_capture}
        printf '%s' '{"ok":true,"items":[1,2]}'
        exit 0
      SH

      result = runner.call(command: "list_playlists", auth: { "fixture" => true }, args: { limit: 10 })

      expect(result).to eq("ok" => true, "items" => [ 1, 2 ])
      expect(JSON.parse(stdin_capture.read)).to eq(
        "command" => "list_playlists",
        "auth" => { "fixture" => true },
        "args" => { "limit" => 10 }
      )
    end

    it "raises HelperError with parsed stdout JSON on non-zero exit" do
      write_helper <<~SH
        #!/bin/sh
        cat >/dev/null
        printf '%s' '{"error":"bad_auth","message":"expired"}'
        printf '%s' 'diagnostic' >&2
        exit 2
      SH

      expect do
        runner.call(command: "validate_auth", auth: {}, args: {})
      end.to raise_error(described_class::HelperError) { |error|
        expect(error.payload).to include("error" => "bad_auth", "message" => "expired")
        expect(error.stderr).to eq("diagnostic")
      }
    end

    it "raises HelperError with raw stderr when stdout is not JSON" do
      write_helper <<~SH
        #!/bin/sh
        cat >/dev/null
        printf '%s' 'not-json'
        printf '%s' 'stderr fallback' >&2
        exit 3
      SH

      expect do
        runner.call(command: "validate_auth", auth: {}, args: {})
      end.to raise_error(described_class::HelperError) { |error|
        expect(error.payload).to include("error" => "helper_failed", "stderr" => "stderr fallback")
      }
    end

    it "raises HelperError when a successful helper response is not JSON" do
      write_helper <<~SH
        #!/bin/sh
        cat >/dev/null
        printf '%s' 'not-json'
        exit 0
      SH

      expect do
        runner.call(command: "list_playlists", auth: {}, args: {})
      end.to raise_error(described_class::HelperError) { |error|
        expect(error.payload).to include("error" => "invalid_json")
      }
    end

    it "kills the helper and raises TimeoutError when it exceeds the timeout" do
      write_helper <<~SH
        #!/bin/sh
        cat >/dev/null
        exec sleep 5
      SH

      expect do
        runner(timeout: 0.1).call(command: "slow", auth: {}, args: {})
      end.to raise_error(described_class::TimeoutError, /timed out/)
    end
  end

  def runner(timeout: 30)
    described_class.new(python_path: "/bin/sh", helper_path: helper_path.to_s, timeout: timeout)
  end

  def write_helper(contents)
    helper_path.write(contents)
    helper_path.chmod(0o755)
  end
end
