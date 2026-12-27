require "erb"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe "templates/ci.rb.erb" do
  def render_ci(rspec:)
    @rspec = rspec
    source = File.read(File.expand_path("../templates/ci.rb.erb", __dir__))
    ERB.new(source, trim_mode: "-").result(binding)
  end

  # Runs the rendered script with stand-in `bundle` and `bin/rails` commands
  # that log their arguments, and returns the logged calls alongside the
  # script's output.
  def run_ci(*args, rspec:, step_script: "")
    Dir.mktmpdir do |dir|
      log = "#{dir}/calls.log"
      File.write(log, "")
      FileUtils.mkdir("#{dir}/bin")
      %w[bundle rails].each do |name|
        File.write("#{dir}/bin/#{name}", "#!/bin/sh\necho \"#{name} $@\" >> '#{log}'\n#{step_script}", perm: 0o755)
      end
      File.write("#{dir}/bin/ci", render_ci(rspec: rspec))
      env = { "PATH" => "#{dir}/bin:#{ENV["PATH"]}" }
      stdout, stderr, status = Open3.capture3(env, RbConfig.ruby, "bin/ci", *args, chdir: dir)
      [File.readlines(log, chomp: true), stderr, status, stdout]
    end
  end

  [0, 7].each do |exit_status|
    it "drains both output streams when the step exits with #{exit_status}", :aggregate_failures do
      # A background process keeps the output pipes open after the step exits.
      step_script = <<~'SH' + "exit #{exit_status}\n"
        (sleep 0.15; printf 'stdout first\nstdout last'; printf 'stderr first\nstderr last' >&2) &
      SH
      _calls, stderr, status, stdout = run_ci("--only", "rspec", rspec: true, step_script: step_script)

      expect(status.exitstatus).to eq(exit_status)
      expect(stdout).to eq("[rspec] stdout first\n[rspec] stdout last")
      expect(stderr).to eq("[rspec] stderr first\n[rspec] stderr last")
    end
  end

  {
    "RSpec" => { rspec: true, step: "rspec", call: "bundle exec rspec" },
    "Minitest" => { rspec: false, step: "test", call: "rails test" }
  }.each do |framework, config|
    context "rendered for #{framework}" do
      rspec, step, call = config.values_at(:rspec, :step, :call)

      shared_examples "a usage error" do |args, message|
        it "prints usage and runs nothing for #{args.join(" ")}" do
          calls, stderr, status = run_ci(*args, rspec: rspec)

          expect(status.exitstatus).to eq(1)
          expect(calls).to be_empty
          expect(stderr).to eq(<<~USAGE)
            #{message}
            Usage: bin/ci [--only STEP[,STEP]] [--no-STEP]
            Valid steps: bundle-audit, brakeman, #{step}
          USAGE
        end
      end

      it_behaves_like "a usage error", ["--only", "nonexistent"], "Unknown step: nonexistent"
      it_behaves_like "a usage error", ["--only", "#{step},nope,other"], "Unknown step: nope, other"
      it_behaves_like "a usage error", ["--no-nonexistent"], "invalid option: --no-nonexistent"
      it_behaves_like "a usage error", ["--only"], "missing argument: --only"

      it "runs the steps named by --only" do
        calls, _stderr, status = run_ci("--only", "#{step},brakeman", rspec: rspec)

        expect(status).to be_success
        expect(calls).to eq([call, "bundle exec brakeman"])
      end

      it "skips steps excluded with --no-STEP" do
        calls, _stderr, status = run_ci("--no-bundle-audit", "--no-#{step}", rspec: rspec)

        expect(status).to be_success
        expect(calls).to eq(["bundle exec brakeman"])
      end
    end
  end
end
