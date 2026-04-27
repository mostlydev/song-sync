require "rails_helper"
require "open3"
require "json"

RSpec.describe "bin/ytm_helper.py", type: :integration do
  let(:helper) { Rails.root.join("bin/ytm_helper.py").to_s }
  let(:python) { Rails.root.join(".venv/bin/python").to_s }

  def run(stdin: nil, args: [])
    Open3.capture3(python, helper, *args, stdin_data: stdin || "")
  end

  it "exits 0 with usage on --help" do
    out, _err, status = run(args: [ "--help" ])
    expect(status.exitstatus).to eq(0)
    expect(out).to match(/usage|commands/i)
  end

  it "exits non-zero with JSON error when stdin is empty" do
    out, _err, status = run(stdin: "")
    expect(status.exitstatus).not_to eq(0)
    body = JSON.parse(out)
    expect(body).to include("error" => "missing_input")
  end

  it "exits non-zero with JSON error for unknown commands" do
    payload = { command: "no_such_command", auth: {}, args: {} }.to_json
    out, _err, status = run(stdin: payload)
    expect(status.exitstatus).not_to eq(0)
    body = JSON.parse(out)
    expect(body).to include("error" => "unknown_command")
    expect(body).to include("command" => "no_such_command")
  end

  it "exits non-zero with JSON error when stdin is malformed JSON" do
    out, _err, status = run(stdin: "{not json")
    expect(status.exitstatus).not_to eq(0)
    body = JSON.parse(out)
    expect(body).to include("error" => "invalid_input")
  end
end
