# Integration tests that actually run `rails new` with the template and verify
# the resulting application generates and boots. These are slow (bundle install
# + generators per combo) and require network access, so they are opt-in.
#
# Run with:
#   RUN_INTEGRATION=1 bundle exec rspec spec/integration/
#
# A single combo:
#   RUN_INTEGRATION=1 bundle exec rspec spec/integration/ -e "Hotwire minimal"
#
# PostgreSQL combos additionally require `pg_config` (libpq) to build the pg
# gem; they are skipped automatically when it is unavailable.

require "json"
require "open3"
require "tmpdir"
require "fileutils"
require "timeout"
require "bundler"
require "yaml"

RSpec.describe "template.rb integration", skip: (ENV["RUN_INTEGRATION"] != "1" ? "Set RUN_INTEGRATION=1 to run" : false) do
  let(:template_path) { File.expand_path("../../template.rb", __dir__) }
  let(:timeout_seconds) { Integer(ENV.fetch("INTEGRATION_TIMEOUT", 900)) }
  let(:hotwire_rspec_apply_answers) do
    %w[n n y] + # defaults, React, importmaps
      %w[n] + # keep the existing Procfile.dev when app:template prompts
      %w[n n n n n y n n n n] # shadcn, lograge, Sidekiq, hashdiff, Auth0, RSpec, PostgreSQL, Ruby Native, Overmind, commit
  end

  def pg_available?
    system("which pg_config > /dev/null 2>&1")
  end

  # Runs `rails new <name> ... -m template.rb` with the given piped answers,
  # then yields (app_path, stdout, stderr, status). Cleans up afterwards.
  def generate_app(name, rails_flags:, answers:, apply_template_separately: false)
    dir = Dir.mktmpdir("rails_template_test_")
    input = answers.join("\n") + "\n"
    cmd = "rails new #{name} #{rails_flags} --force"
    cmd += " -m #{template_path}" unless apply_template_separately

    # Run outside this suite's bundler context so the generated app uses its own
    # Gemfile (otherwise BUNDLE_GEMFILE points at this repo's rspec-only Gemfile).
    stdout = stderr = status = nil
    Bundler.with_unbundled_env do
      Timeout.timeout(timeout_seconds) do
        stdout, stderr, status = Open3.capture3(cmd, stdin_data: input, chdir: dir)
        if status.success? && apply_template_separately
          stdout, stderr, status = Open3.capture3(
            "bin/rails", "app:template", "LOCATION=#{template_path}",
            stdin_data: input, chdir: File.join(dir, name)
          )
        end
      end
    end

    yield File.join(dir, name), stdout, stderr, status
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # `bin/rails runner` succeeds → the app boots without load errors.
  def app_boots?(app_path)
    stdout = status = nil
    Bundler.with_unbundled_env do
      stdout, _stderr, status = Open3.capture3("bin/rails runner \"puts 'BOOT_OK'\"", chdir: app_path)
    end
    status.success? && stdout.include?("BOOT_OK")
  end

  # zeitwerk:check passes → all autoloaded constants resolve.
  def zeitwerk_ok?(app_path)
    status = nil
    Bundler.with_unbundled_env do
      _stdout, _stderr, status = Open3.capture3("bin/rails zeitwerk:check", chdir: app_path)
    end
    status.success?
  end

  # bin/rails routes succeeds → routes.rb loads without duplicate route names or syntax errors.
  def routes_ok?(app_path)
    stdout = stderr = status = nil
    Bundler.with_unbundled_env do
      stdout, stderr, status = Open3.capture3("bin/rails routes", chdir: app_path)
    end
    [status.success?, stdout, stderr]
  end

  def expect_rubocop_passes(app_path)
    Bundler.with_unbundled_env do
      output, status = Open3.capture2e("bin/rubocop", "-f", "github", chdir: app_path)
      expect(status.success?).to be(true), output
    end
  end

  def run_in_env(app_path, env, ruby)
    stdout = stderr = nil
    Bundler.with_unbundled_env do
      stdout, stderr, _status = Open3.capture3(
        { "RAILS_ENV" => env, "SECRET_KEY_BASE_DUMMY" => "1" },
        "bin/rails", "runner", ruby,
        chdir: app_path
      )
    end
    stdout.lines.last&.strip || stderr
  end

  def queue_adapter(app_path, env)
    run_in_env(app_path, env, "puts ActiveJob::Base.queue_adapter_name")
  end

  # Requests a Sidekiq Web asset, which is served without a Redis connection.
  def sidekiq_web_status(app_path, env)
    run_in_env(app_path, env, <<~RUBY)
      session = ActionDispatch::Integration::Session.new(Rails.application)
      session.host!("localhost")
      session.https!
      session.get("/admin/jobs/stylesheets/style.css")
      puts session.response.status
    RUBY
  end

  # Renders a component preview through both Rails' own preview route and Lookbook's.
  def render_previews(app_path, previews_dir:)
    FileUtils.mkdir_p(File.join(app_path, previews_dir, "components/previews"))
    File.write(File.join(app_path, "app/components/probe_component.rb"), <<~RUBY)
      class ProbeComponent < ViewComponent::Base
        erb_template "<p>PROBE</p>"
      end
    RUBY
    File.write(File.join(app_path, previews_dir, "components/previews/probe_component_preview.rb"), <<~RUBY)
      class ProbeComponentPreview < ViewComponent::Preview
        layout "view_component_preview"

        def default
          render ProbeComponent.new
        end

        # @display bg_color red
        def colored
          render ProbeComponent.new
        end
      end
    RUBY
    File.write(File.join(app_path, "tmp/render_previews.rb"), <<~RUBY)
      require "json"
      session = ActionDispatch::Integration::Session.new(Rails.application)
      session.host! "localhost"
      pages = %w[
        /rails/view_components/probe_component/default
        /lookbook/preview/probe/default
        /lookbook/preview/probe/colored
      ].to_h do |path|
        session.get(path)
        [path, [session.response.status, session.response.body]]
      end
      puts "PAGES=" + pages.to_json
    RUBY

    stdout = stderr = nil
    Bundler.with_unbundled_env do
      stdout, stderr, _status = Open3.capture3("bin/rails runner tmp/render_previews.rb", chdir: app_path)
    end
    json = stdout[/^PAGES=(.*)$/, 1] or raise "preview render failed:\n#{stderr[-2000..] || stderr}"
    JSON.parse(json).values
  end

  shared_examples "renders component previews" do |previews_dir:, script_tag:|
    it "renders previews with working JavaScript on the Rails and Lookbook routes" do
      generate_app(app_name, rails_flags: rails_flags, answers: answers) do |app, _stdout, _stderr, _status|
        rails_route, lookbook, colored = render_previews(app, previews_dir: previews_dir)

        aggregate_failures do
          [rails_route, lookbook, colored].each do |status, body|
            expect(status).to eq(200)
            expect(body).to include("PROBE")
            expect(body).to match(script_tag)
          end
          expect(colored.last).to include('style="background-color:red"')
        end
      end
    end
  end

  shared_examples "a generated app" do |gemfile_includes:, gemfile_excludes:, files_present:, react: false, postgres: false|
    it "generates, boots, loads routes, and passes zeitwerk:check" do
      generate_app(app_name, rails_flags: rails_flags, answers: answers) do |app, stdout, stderr, status|
        aggregate_failures do
          expect(status.exitstatus).to eq(0),
            "rails new exited #{status.exitstatus}\n--- STDOUT ---\n#{stdout[-2000..]}\n--- STDERR ---\n#{stderr[-2000..]}"

          gemfile = File.read(File.join(app, "Gemfile"))
          gemfile_includes.each { |g| expect(gemfile).to include(g) }
          gemfile_excludes.each { |g| expect(gemfile).not_to include(g) }

          files_present.each { |f| expect(File.exist?(File.join(app, f))).to be(true), "expected #{f} to exist" }

          setup = File.read(File.join(app, "bin/setup"))
          workflow = YAML.load_file(File.join(app, ".github/workflows/ci.yml"))
          test_job = workflow.fetch("jobs").fetch("test")
          if postgres
            expect(test_job.fetch("services").fetch("postgres")).to include("image" => "postgres")
          end
          test_steps = test_job.fetch("steps")
          test_step = test_steps.find { |step| step["name"] == "Run tests" }
          client_step = test_steps.find { |step| step["name"] == "Install matching PostgreSQL client" }
          if postgres && gemfile_includes.include?("rspec-rails")
            expect(client_step).to include(
              "shell" => "bash",
              "env" => { "POSTGRES_SERVICE_ID" => '${{ job.services.postgres.id }}' },
              "run" => a_string_including('printenv PG_MAJOR', 'postgresql-client-$pg_major', '>> "$GITHUB_PATH"')
            )
            expect(test_steps.index(client_step)).to be < test_steps.index(test_step)
            expect(test_step.fetch("env")).to include("DATABASE_URL" => "postgres://postgres:postgres@localhost:5432")
          else
            expect(client_step).to be_nil
          end
          test_command = if gemfile_includes.include?("rspec-rails")
            react ? "bin/rails db:prepare && bundle exec rspec" : "bin/rails db:prepare assets:precompile && bundle exec rspec"
          else
            "bin/rails db:test:prepare test"
          end
          expect(test_step).to include("run" => test_command, "env" => a_hash_including("RAILS_ENV" => "test"))
          dockerfile = File.read(File.join(app, "Dockerfile"))
          if react
            expect(setup).to match(/system! "npm", "ci".*bin\/rails db:prepare/m)
            expect(test_steps.last(3)).to match([
              a_hash_including("uses" => "actions/setup-node@v4"),
              a_hash_including("run" => "npm ci"),
              a_hash_including("name" => "Run tests")
            ])
            expect(dockerfile).to include("AS node", "COPY --from=node", "COPY package.json package-lock.json ./")
            expect(dockerfile).to match(/RUN npm ci --include=dev.*RUN .*assets:precompile/m)
          else
            expect(setup).not_to include("npm")
            expect(test_steps).not_to include(a_hash_including("run" => "npm ci"))
            expect(dockerfile).not_to include("npm", "AS node")
          end

          # Default Gemfile already ships bundler-audit; ensure no duplicate line.
          expect(gemfile.scan(/^\s*gem ["']bundler-audit["']/).size).to be <= 1

          expect(app_boots?(app)).to be(true), "app failed to boot via bin/rails runner"
          expect(zeitwerk_ok?(app)).to be(true), "zeitwerk:check failed"

          routes_passed, _routes_out, routes_err = routes_ok?(app)
          expect(routes_passed).to be(true), "bin/rails routes failed:\n#{routes_err}"
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Hotwire minimal: importmaps, RSpec, sqlite (no Auth0/Sidekiq/PG)
  # ---------------------------------------------------------------------------
  describe "Hotwire minimal (importmaps, RSpec, sqlite)" do
    # use_defaults? n | react? n | importmaps? y | shadcn? n | lograge? n |
    # sidekiq? n | hashdiff? n | auth0? n | rspec? y | postgres? n |
    # ruby_native? n | overmind? n | commit? n
    let(:app_name) { "hotwire_minimal" }
    let(:answers) { %w[n n y n n n n n y n n n n] }
    let(:rails_flags) { "--css=tailwind --skip-system-test" }

    include_examples "a generated app",
      gemfile_includes: %w[view_component lookbook rspec-rails dotenv-rails mission_control-jobs],
      gemfile_excludes: %w[inertia_rails vite_rails sidekiq omniauth-auth0],
      files_present: ["app/components/.keep", "spec/components/previews/.keep", "bin/cli", "bin/ci"]

    include_examples "renders component previews", previews_dir: "spec", script_tag: /<script type="importmap"/
  end

  describe "generated RuboCop checks" do
    {
      "Hotwire minimal" => [%w[n n y n n n n n n n n n n], ""],
      "Hotwire minimal with Auth0, guests and RSpec" => [
        %w[n n y n n n n y y n n n] + ["", "", "", "y", "n"], "--skip-test"
      ]
    }.each do |variant, (answers, extra_flags)|
      it "passes for #{variant}" do
        generate_app("lint_app", rails_flags: "--css=tailwind --skip-system-test #{extra_flags}", answers: answers) do |app, stdout, stderr, status|
          expect(status.exitstatus).to eq(0), "#{stdout}\n#{stderr}"
          expect_rubocop_passes(app)
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Hotwire with esbuild: previews load the bundled entry point, not an importmap
  # ---------------------------------------------------------------------------
  describe "Hotwire esbuild (minitest, sqlite)" do
    # use_defaults? n | react? n | importmaps? n | shadcn? n | lograge? n |
    # sidekiq? n | hashdiff? n | auth0? n | rspec? n | postgres? n |
    # ruby_native? n | overmind? n | commit? n
    let(:app_name) { "hotwire_esbuild" }
    let(:answers) { %w[n n n n n n n n n n n n n] }
    let(:rails_flags) { "--javascript=esbuild --css=tailwind --skip-system-test" }

    include_examples "renders component previews",
      previews_dir: "test", script_tag: /<script src="\/assets\/application-[^"]+\.js"[^>]*type="module"/
  end

  describe "Hotwire esbuild minimal (RSpec with --skip-test, sqlite)" do
    it "builds the JavaScript and CSS bundles on a clean checkout before running RSpec" do
      flags = "--javascript=esbuild --css=tailwind --skip-test"
      answers = %w[n n n n n n n n y n n n n]
      generate_app("hotwire_esbuild_rspec", rails_flags: flags, answers: answers) do |app, stdout, stderr, status|
        expect(status.exitstatus).to eq(0), "#{stdout[-2000..]}\n#{stderr[-2000..]}"

        bundles = %w[application.js application.css].map { |file| File.join(app, "app/assets/builds", file) }
        FileUtils.rm_f(bundles)
        test_step = YAML.load_file(File.join(app, ".github/workflows/ci.yml"))
          .fetch("jobs").fetch("test").fetch("steps").find { |step| step["name"] == "Run tests" }

        Bundler.with_unbundled_env do
          output, errors, result = Open3.capture3(test_step.fetch("env"), test_step.fetch("run"), chdir: app)
          expect(result.exitstatus).to eq(0), "#{output}\n#{errors}"
          expect(output).to match(/[1-9][0-9]* examples?, 0 failures/)
        end
        expect(bundles).to all(satisfy { |file| File.size?(file) })
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Sidekiq minimal: importmaps, minitest, sqlite
  # ---------------------------------------------------------------------------
  describe "Sidekiq minimal (sqlite)" do
    # use_defaults? n | react? n | importmaps? y | shadcn? n | lograge? n |
    # sidekiq? y | hashdiff? n | auth0? n | rspec? n |
    # postgres? n | ruby_native? n | overmind? n | commit? n
    let(:answers) { %w[n n y n n y n n n n n n n] }

    it "uses Sidekiq in every environment" do
      generate_app("sidekiq_minimal", rails_flags: "--css=tailwind --skip-system-test", answers: answers) do |app, _stdout, stderr, status|
        expect(status.exitstatus).to eq(0), stderr[-2000..]

        adapters = %w[development test production].to_h { |env| [env, queue_adapter(app, env)] }
        expect(adapters).to eq("development" => "sidekiq", "test" => "sidekiq", "production" => "sidekiq")
      end
    end

    it "serves Sidekiq Web in development only" do
      generate_app("sidekiq_minimal", rails_flags: "--css=tailwind --skip-system-test", answers: answers) do |app, _stdout, stderr, status|
        expect(status.exitstatus).to eq(0), stderr[-2000..]

        statuses = %w[development production].to_h { |env| [env, sidekiq_web_status(app, env)] }
        expect(statuses).to eq("development" => "200", "production" => "404")
      end
    end
  end

  describe "PostgreSQL + Sidekiq production boot" do
    before { skip "requires pg_config (libpq) to build the pg gem" unless pg_available? }

    # use_defaults? n | react? n | importmaps? y | shadcn? n | lograge? n |
    # sidekiq? y | hashdiff? n | auth0? n | rspec? n |
    # postgres? y | ruby_native? n | overmind? n | commit? n
    let(:answers) { %w[n n y n n y n n n y n n n] }

    it "boots in production with Solid gems retained without starting Solid Queue in Puma" do
      generate_app("pg_sidekiq", rails_flags: "--database=postgresql --css=tailwind --skip-system-test", answers: answers) do |app, _stdout, stderr, status|
        expect(status.exitstatus).to eq(0), stderr[-2000..]

        expect(File.read(File.join(app, "Gemfile"))).to include('gem "solid_queue"', 'gem "solid_cache"', 'gem "solid_cable"')
        expect(queue_adapter(app, "production")).to eq("sidekiq")
        expect(File.read(File.join(app, "config/puma.rb"))).not_to include("plugin :solid_queue")
        expect(File.read(File.join(app, "config/deploy.yml"))).not_to include("SOLID_QUEUE_IN_PUMA")
        test_job = YAML.load_file(File.join(app, ".github/workflows/ci.yml")).fetch("jobs").fetch("test")
        expect(test_job.fetch("services").fetch("postgres")).to include("image" => "postgres")
        expect(test_job.fetch("steps")).not_to include(a_hash_including("name" => "Install matching PostgreSQL client"))
      end
    end
  end

  # ---------------------------------------------------------------------------
  # React minimal: Inertia + Vite, minitest, sqlite
  # ---------------------------------------------------------------------------
  describe "React minimal (Inertia/Vite, sqlite)" do
    # use_defaults? n | react? y | lograge? n | sidekiq? n | hashdiff? n |
    # auth0? n | rspec? n | postgres? n | ruby_native? n | overmind? n |
    # commit? n   (no importmaps prompt for React)
    let(:app_name) { "react_minimal" }
    let(:answers) { %w[n y n n n n n n n n n] }
    let(:rails_flags) { "--css=tailwind --skip-system-test --skip-hotwire --skip-jbuilder" }

    include_examples "a generated app",
      react: true,
      gemfile_includes: %w[inertia_rails vite_rails dotenv-rails mission_control-jobs],
      gemfile_excludes: %w[view_component lookbook sidekiq omniauth-auth0],
      files_present: ["bin/cli", "bin/ci", "vite.config.ts"]
  end

  describe "React minimal (RSpec with --skip-test, sqlite)" do
    it "restores the test job, installs npm dependencies, and runs RSpec examples" do
      answers = %w[n y n n n n y n n n n]
      flags = "--css=tailwind --skip-test --skip-hotwire --skip-jbuilder"
      generate_app("react_rspec_skip_test", rails_flags: flags, answers: answers) do |app, stdout, stderr, status|
        expect(status.exitstatus).to eq(0), "#{stdout[-2000..]}\n#{stderr[-2000..]}"

        jobs = YAML.load_file(File.join(app, ".github/workflows/ci.yml")).fetch("jobs")
        expect(jobs.keys).to include("scan_ruby", "lint", "test")
        expect(jobs.keys).not_to include("system-test")
        steps = jobs.fetch("test").fetch("steps")
        expect(steps.last(3)).to match([
          a_hash_including("uses" => "actions/setup-node@v4"),
          a_hash_including("run" => "npm ci"),
          a_hash_including("name" => "Run tests", "run" => "bin/rails db:prepare && bundle exec rspec")
        ])

        test_step = steps.last
        Bundler.with_unbundled_env do
          output, errors, result = Open3.capture3(test_step.fetch("env"), test_step.fetch("run"), chdir: app)
          expect(result.exitstatus).to eq(0), "#{output}\n#{errors}"
          expect(output).to match(/[1-9][0-9]* examples?, 0 failures/)
        end
      end
    end
  end

  describe "Hotwire minimal (RSpec without Active Record)" do
    it "runs RSpec without database preparation when the template is applied separately" do
      flags = "--css=tailwind --skip-test --skip-active-record"
      generate_app("hotwire_without_active_record", rails_flags: flags, answers: hotwire_rspec_apply_answers, apply_template_separately: true) do |app, stdout, stderr, status|
        expect(status.exitstatus).to eq(0), "#{stdout[-2000..]}\n#{stderr[-2000..]}"
        expect(File.exist?(File.join(app, "config/database.yml"))).to be(false)
        gemfile = File.read(File.join(app, "Gemfile"))
        expect(gemfile).to include('gem "rspec-rails"')
        expect(gemfile).not_to include("mission_control-jobs")
        expect(File).to exist(File.join(app, "spec/rails_helper.rb"))
        expect(File.read(File.join(app, "config/routes.rb"))).not_to include("MissionControl::Jobs::Engine")

        test_step = YAML.load_file(File.join(app, ".github/workflows/ci.yml"))
          .fetch("jobs").fetch("test").fetch("steps").find { |step| step["name"] == "Run tests" }
        expect(test_step.fetch("run")).to eq("bin/rails assets:precompile && bundle exec rspec")

        Bundler.with_unbundled_env do
          env = test_step.fetch("env").merge("CI" => "true")
          output, errors, result = Open3.capture3(env, test_step.fetch("run"), chdir: app)
          expect(result.exitstatus).to eq(0), "#{output}\n#{errors}"
          expect(output).to match(/[1-9][0-9]* examples?, 0 failures/)
        end
      end
    end
  end

  describe "RSpec with MySQL-compatible adapters" do
    { "mysql" => "mysql2", "trilogy" => "trilogy" }.each do |database, adapter|
      it "restores the #{database} service and URL when the template is applied separately" do
        if database == "mysql"
          skip "requires mysql_config or mariadb_config to build mysql2" unless system("command -v mysql_config || command -v mariadb_config", out: File::NULL)
        end

        flags = "--database=#{database} --css=tailwind --skip-test"
        generate_app("rspec_#{database}", rails_flags: flags, answers: hotwire_rspec_apply_answers, apply_template_separately: true) do |app, stdout, stderr, status|
          expect(status.exitstatus).to eq(0), "#{stdout[-2000..]}\n#{stderr[-2000..]}"

          job = YAML.load_file(File.join(app, ".github/workflows/ci.yml")).fetch("jobs").fetch("test")
          expect(job.fetch("services").fetch("mysql")).to include("image" => "mysql")
          steps = job.fetch("steps")
          if database == "mysql"
            expect(steps).to include(a_hash_including("name" => "Install packages", "run" => a_string_including("default-libmysqlclient-dev")))
          end
          test_step = steps.find { |step| step["name"] == "Run tests" }
          expect(test_step).to include(
            "env" => a_hash_including("DATABASE_URL" => "#{adapter}://127.0.0.1:3306"),
            "run" => "bin/rails db:prepare assets:precompile && bundle exec rspec"
          )
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Hotwire full: PG + Sidekiq + Auth0 + Guest + RSpec + lograge + hashdiff
  # ---------------------------------------------------------------------------
  describe "Hotwire full (PG + Sidekiq + Auth0 + Guest + RSpec)" do
    before { skip "requires pg_config (libpq) to build the pg gem" unless pg_available? }

    # use_defaults? n | react? n | importmaps? y | shadcn? n | lograge? y |
    # sidekiq? y | hashdiff? y | auth0? y | rspec? y |
    # postgres? y | ruby_native? n | overmind? n | <cid> | <secret> |
    # <domain> | guest? y | commit? n
    let(:app_name) { "hotwire_full" }
    let(:answers) { %w[n n y n y y y y y y n n test-cid test-csec test.auth0.com y n] }
    let(:rails_flags) { "--database=postgresql --css=tailwind --skip-system-test" }

    include_examples "a generated app",
      postgres: true,
      gemfile_includes: %w[view_component sidekiq omniauth-auth0 lograge hashdiff rspec-rails],
      gemfile_excludes: %w[inertia_rails vite_rails mission_control-jobs],
      files_present: ["config/initializers/sidekiq.rb", "app/models/user.rb", "bin/ci"]
  end

  # ---------------------------------------------------------------------------
  # React + Postgres + RSpec (restored job after --skip-test, no Auth0/Sidekiq)
  # ---------------------------------------------------------------------------
  describe "React + Postgres + RSpec with --skip-test" do
    before { skip "requires pg_config (libpq) to build the pg gem" unless pg_available? }

    # use_defaults? n | react? y | lograge? n | sidekiq? n | hashdiff? n |
    # auth0? n | rspec? y | postgres? y | ruby_native? n | overmind? n |
    # commit? n
    let(:app_name) { "react_pg_rspec" }
    let(:answers) { %w[n y n n n n y y n n n] }
    let(:rails_flags) { "--database=postgresql --css=tailwind --skip-system-test --skip-hotwire --skip-jbuilder --skip-test" }

    include_examples "a generated app",
      react: true,
      postgres: true,
      gemfile_includes: %w[inertia_rails vite_rails rspec-rails mission_control-jobs],
      gemfile_excludes: %w[view_component sidekiq omniauth-auth0],
      files_present: ["bin/cli", "bin/ci", "vite.config.ts"]
  end
end
