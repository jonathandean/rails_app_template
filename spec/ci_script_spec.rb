require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe "templates/ci.rb" do
  let(:script) { File.expand_path("../templates/ci.rb", __dir__) }

  # Runs the script with a stand-in `bundle` that logs its arguments, and
  # returns the logged calls alongside the script's output.
  def run_ci(*args)
    Dir.mktmpdir do |dir|
      log = "#{dir}/calls.log"
      File.write(log, "")
      File.write("#{dir}/bundle", "#!/bin/sh\necho \"$@\" >> '#{log}'\n", perm: 0o755)
      env = { "PATH" => "#{dir}:#{ENV["PATH"]}" }
      _stdout, stderr, status = Open3.capture3(env, RbConfig.ruby, script, *args)
      [File.readlines(log, chomp: true), stderr, status]
    end
  end

  shared_examples "a usage error" do |args, message|
    it "prints usage and runs nothing for #{args.join(" ")}" do
      calls, stderr, status = run_ci(*args)

      expect(status.exitstatus).to eq(1)
      expect(calls).to be_empty
      expect(stderr).to eq(<<~USAGE)
        #{message}
        Usage: bin/ci [--only STEP[,STEP]] [--no-STEP]
        Valid steps: bundle-audit, brakeman, rspec
      USAGE
    end
  end

  it_behaves_like "a usage error", ["--only", "nonexistent"], "Unknown step: nonexistent"
  it_behaves_like "a usage error", ["--only", "rspec,nope,other"], "Unknown step: nope, other"
  it_behaves_like "a usage error", ["--no-nonexistent"], "invalid option: --no-nonexistent"
  it_behaves_like "a usage error", ["--only"], "missing argument: --only"

  it "runs the steps named by --only" do
    calls, _stderr, status = run_ci("--only", "rspec,brakeman")

    expect(status).to be_success
    expect(calls).to eq(["exec rspec", "exec brakeman"])
  end

  it "skips steps excluded with --no-STEP" do
    calls, _stderr, status = run_ci("--no-bundle-audit", "--no-rspec")

    expect(status).to be_success
    expect(calls).to eq(["exec brakeman"])
  end
end
