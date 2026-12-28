require "erb"
require "open3"
require "openssl"
require "shellwords"
require "tmpdir"
require "yaml"

RSpec.describe "template.rb" do
  let(:template_path) { File.expand_path("../template.rb", __dir__) }

  # Base answers: everything declined except the minimum needed to avoid
  # prompts that are only reached conditionally.
  let(:base_answers) do
    {
      use_defaults: false,
      react: false,
      importmaps: true,
      lograge: false,
      sidekiq: false,
      hashdiff: false,
      auth0: false,
      rspec: false,
      postgres: false,
      shadcn: false,
      ruby_native: false,
      overmind: false,
      git_commit: false,
    }
  end

  def run_template(overrides = {}, seed_files = {})
    answers = base_answers.merge(overrides)
    harness = TemplateHarness.new(answers)
    harness.apply(template_path, seed_files: seed_files)
    harness
  end

  # ---------------------------------------------------------------------------
  # Gems that are always added regardless of options
  # ---------------------------------------------------------------------------
  describe "unconditional gems" do
    subject(:h) { run_template }

    %w[dry-configurable dry-struct dry-validation pastel thor tty-option tty-progressbar annotaterb dotenv-rails factory_bot_rails bundler-audit].each do |gem_name|
      it "adds #{gem_name}" do
        expect(h).to have_gem(gem_name)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Unconditional file operations
  # ---------------------------------------------------------------------------
  describe "unconditional files and setup" do
    subject(:h) { run_template }

    it "creates .env" do
      expect(h.has_created_file?(".env")).to be true
    end

    it "copies bin/cli" do
      expect(h.has_copied_file?("bin/cli")).to be true
    end

    it "copies app/cli/example_subcommand.rb" do
      expect(h.has_copied_file?("app/cli/example_subcommand.rb")).to be true
    end

    it "renders bin/ci" do
      expect(h.templated_content("bin/ci")).to include("STEPS = {")
    end

    it "copies application_service.rb" do
      expect(h.has_copied_file?("app/services/application_service.rb")).to be true
    end

    it "creates the types.rb initializer" do
      expect(h.initializers).to include("types.rb")
    end

    it "appends local env files to .gitignore" do
      appended = h.appended_files.find { |a| a.args.first == ".gitignore" }
      expect(appended).not_to be_nil
      expect(appended.args[1]).to include(".env.development.local")
      expect(appended.args[1]).to include(".env.local")
    end

    it "generates annotate_rb:install and annotate_rb:update_config" do
      expect(h.has_generator?("annotate_rb:install")).to be true
      expect(h.has_generator?("annotate_rb:update_config")).to be true
    end

    it "generates the Home controller with index action" do
      expect(h.has_generator?("controller Home index")).to be true
    end

    it "adds root route" do
      expect(h.has_route?("root to:")).to be true
    end

    it "initializes git" do
      expect(h.git_commands.any? { |a| a.args.include?(:init) }).to be true
    end
  end

  describe "generated bin/dev" do
    def run_dev(harness, manager, *args, port: nil, exit_status: nil)
      script = harness.actions_of(:create_file).find { |action| action.args.first == "bin/dev" }.args.last
      Dir.mktmpdir do |dir|
        Dir.mkdir(File.join(dir, "bin"))
        File.write(File.join(dir, "bin/dev"), script)
        manager_path = File.join(dir, "bin", manager)
        File.write(manager_path, <<~SH)
          #!/usr/bin/env sh
          printf '%s\n' "$PORT" "$@"
          exit "${MANAGER_EXIT_STATUS:-0}"
        SH
        File.chmod(0o755, manager_path)

        Open3.capture3(
          { "PATH" => "#{dir}/bin:#{ENV.fetch("PATH")}", "PORT" => port, "MANAGER_EXIT_STATUS" => exit_status },
          "sh", "bin/dev", *args, chdir: dir
        )
      end
    end

    shared_examples "a process manager wrapper" do |manager, *prefix|
      it "defaults to port 3000 without adding arguments" do
        stdout, _, status = run_dev(h, manager)
        expect(status).to be_success
        expect(stdout.lines(chomp: true)).to eq(["3000", *prefix, "start", "-f", "Procfile.dev"])
      end

      it "preserves PORT and forwards arguments without splitting or dropping them" do
        args = ["-p", "3903", "two words", ""]
        stdout, _, status = run_dev(h, manager, *args, port: "4200")
        expect(status).to be_success
        expect(stdout.lines(chomp: true)).to eq(["4200", *prefix, "start", "-f", "Procfile.dev", *args])
      end

      it "returns the process manager's exit status" do
        _, _, status = run_dev(h, manager, exit_status: "23")
        expect(status.exitstatus).to eq(23)
      end
    end

    context "with Overmind" do
      subject(:h) { run_template(overmind: true) }

      include_examples "a process manager wrapper", "overmind"
    end

    context "with Foreman" do
      subject(:h) { run_template(overmind: false) }

      include_examples "a process manager wrapper", "bundle", "exec", "foreman"
    end
  end

  describe "generated Procfile.dev" do
    { false => "css: bin/rails tailwindcss:watch", true => "vite: bin/vite dev" }.each do |react, watcher|
      it "puts web before #{watcher.split(':').first} so it receives the base port" do
        h = run_template(react: react)
        procfile = h.actions_of(:create_file).find { |action| action.args.first == "Procfile.dev" }.args.last
        expect(procfile.lines(chomp: true)).to eq(["web: bin/rails server", watcher])
      end
    end
  end

  # ---------------------------------------------------------------------------
  # React / Inertia.js option
  # ---------------------------------------------------------------------------
  describe "React / Inertia.js option" do
    context "when React is selected" do
      subject(:h) { run_template(react: true) }

      it "adds inertia_rails gem" do
        expect(h).to have_gem("inertia_rails")
      end

      it "adds vite_rails gem" do
        expect(h).to have_gem("vite_rails")
      end

      it "does NOT add view_component gem" do
        expect(h).not_to have_gem("view_component")
      end

      it "does NOT add lookbook gem" do
        expect(h).not_to have_gem("lookbook")
      end

      it "runs vite install" do
        expect(h.has_command?("vite install")).to be true
      end

      it "runs npm install for vite-plugin-rails" do
        expect(h.has_command?("npm i vite-plugin-rails")).to be true
      end

      { "" => "24", "lts/krypton" => "24", "22" => "22", "v24.24.0" => "24.24.0" }.each do |version, tag|
        it "uses Docker Node tag #{tag} for .node-version #{version.inspect}" do
          harness = TemplateHarness.new(base_answers.merge(react: true))
          harness.apply(template_path, seed_files: {
            ".node-version" => "#{version}\n",
            "Dockerfile" => "ARG RUBY_VERSION=3.4.13\n"
          })

          expect(harness.inserted_files.map(&:args)).to include(
            ["Dockerfile", a_string_starting_with("ARG NODE_VERSION=#{tag}\n")]
          )
        end
      end

      it "runs inertia:install generator" do
        expect(h.has_generator?("inertia:install")).to be true
      end

      it "defines root route before running inertia:install" do
        root_idx = h.actions.index { |a| a.type == :route && a.args.first.to_s.include?("root to:") }
        inertia_idx = h.actions.index { |a| a.type == :generate && a.args.join(" ").include?("inertia:install") }
        expect(root_idx).not_to be_nil
        expect(inertia_idx).not_to be_nil
        expect(root_idx).to be < inertia_idx
      end

      it "gsubs vite.config.ts to use ViteRails" do
        gsubs = h.gsubbed_files
        expect(gsubs.any? { |a| a.args[1].include?("vite-plugin-ruby") }).to be true
        expect(gsubs.any? { |a| a.args[2].include?("vite-plugin-rails") }).to be true
      end

      it "adds autoload_paths without components/previews" do
        autoload_envs = h.environments.select { |a| a.args.first.to_s.include?("autoload_paths") }
        expect(autoload_envs).not_to be_empty
        code = autoload_envs.first.args.first
        expect(code).to include("app/services")
        expect(code).not_to include("app/components")
        expect(code).not_to include("spec/components/previews")
      end

      it "does not ask about importmaps" do
        # importmaps prompt only shown in Hotwire path
        expect { run_template(react: true) }.not_to raise_error
      end
    end

    context "when Hotwire is selected (React declined)" do
      subject(:h) { run_template(react: false, importmaps: true) }

      it "adds view_component gem" do
        expect(h).to have_gem("view_component")
      end

      it "adds lookbook gem in development group" do
        expect(h.gem_in_group?("lookbook", :development)).to be true
      end

      it "does NOT add inertia_rails gem" do
        expect(h).not_to have_gem("inertia_rails")
      end

      it "does NOT add vite_rails gem" do
        expect(h).not_to have_gem("vite_rails")
      end

      it "adds Lookbook engine route" do
        expect(h.has_route?("Lookbook::Engine")).to be true
      end

      it "creates app/components/.keep" do
        expect(h.has_created_file?("app/components/.keep")).to be true
      end

      it "creates test/components/previews/.keep (minitest default)" do
        expect(h.has_created_file?("test/components/previews/.keep")).to be true
      end

      it "configures view_component previews.paths in development" do
        # Rails 8.1 / ViewComponent 4.x use previews.paths (preview_paths returns nil)
        expect(h.has_environment?("view_component.previews.paths", env: "development")).to be true
      end

      it "preserves runtime interpolation of Rails.root in preview path" do
        # The string written into development.rb must contain literal `#{Rails.root}`
        # so Rails interpolates it at app load time, not at template-eval time.
        env = h.environments.find { |a| a.args.first.to_s.include?("previews.paths") }
        expect(env.args.first).to include('#{Rails.root}')
      end

      it "adds autoload_paths including components and previews" do
        autoload_envs = h.environments.select { |a| a.args.first.to_s.include?("autoload_paths") }
        code = autoload_envs.first.args.first
        expect(code).to include("app/components")
        expect(code).to include("test/components/previews")
        expect(code).to include("app/services")
      end

      it "does not leak template-time `rspec` variable into application.rb" do
        # Regression: a single-quoted heredoc previously embedded literal
        # `#{rspec ? 'spec' : 'test'}` into application.rb, raising NameError
        # at Rails boot.
        autoload_envs = h.environments.select { |a| a.args.first.to_s.include?("autoload_paths") }
        code = autoload_envs.first.args.first
        expect(code).not_to include('#{rspec')
        expect(code).not_to include("rspec ?")
      end

      it "inserts flash markup into application layout" do
        flash_inserts = h.inserted_files.select { |a| a.args.first.to_s.include?("application.html.erb") }
        expect(flash_inserts).not_to be_empty
        expect(flash_inserts.first.args[1]).to include("flash.each")
      end

      context "with RSpec enabled" do
        subject(:h) { run_template(react: false, importmaps: true, rspec: true) }

        it "creates spec/components/previews/.keep" do
          expect(h.has_created_file?("spec/components/previews/.keep")).to be true
        end

        it "adds autoload_paths including spec/components/previews" do
          autoload_envs = h.environments.select { |a| a.args.first.to_s.include?("autoload_paths") }
          code = autoload_envs.first.args.first
          expect(code).to include("spec/components/previews")
        end

        it "uses spec dir in view_component previews.paths" do
          env = h.environments.find { |a| a.args.first.to_s.include?("previews.paths") }
          expect(env.args.first).to include("spec/components/previews")
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Importmaps sub-option (Hotwire path only)
  # ---------------------------------------------------------------------------
  # Installers that `rails new --skip-bundle` leaves unrun
  # ---------------------------------------------------------------------------
  describe "installers skipped by `rails new --skip-bundle`" do
    let(:gemfile) do
      %w[turbo-rails stimulus-rails solid_cache solid_queue solid_cable].map { |g| %(gem "#{g}"\n) }.join
    end
    let(:hotwire) { "bin/rails turbo:install stimulus:install" }
    let(:solid) { %w[solid_cache solid_queue solid_cable].map { |g| "bin/rails #{g}:install" } }

    def install_commands(overrides = {}, files = {})
      harness = TemplateHarness.new(base_answers.merge(overrides))
      harness.apply(template_path, seed_files: { "Gemfile" => gemfile }.merge(files))
      harness.commands.grep(/(turbo|solid_\w+):install/)
    end

    it "installs Hotwire and the Solid gems" do
      expect(install_commands).to eq([hotwire, *solid])
    end

    it "installs only the Solid gems on the React path" do
      expect(install_commands(react: true)).to eq(solid)
    end

    it "leaves Hotwire alone without importmaps" do
      expect(install_commands(importmaps: false)).to eq(solid)
    end

    it "keeps Sidekiq as the job backend" do
      expect(install_commands(sidekiq: true, mission_control: true)).to eq([hotwire, solid[0], solid[2]])
    end

    it "does not reinstall what `rails new` already set up" do
      installed = %w[app/javascript/controllers/index.js config/cache.yml config/queue.yml]
      files = installed.to_h { |f| [f, ""] }.merge("config/cable.yml" => "adapter: solid_cable\n")
      expect(install_commands({}, files)).to be_empty
    end

    describe "queue and cable schemas under PostgreSQL's SQL schema format" do
      let(:database_yml) do
        "  cache:\n    migrations_paths: db/cache_migrate\n" \
        "  queue:\n    migrations_paths: db/queue_migrate\n" \
        "  cable:\n    migrations_paths: db/cable_migrate\n"
      end

      def patched_database_yml(postgres:)
        harness = TemplateHarness.new(base_answers.merge(postgres: postgres))
        harness.apply(template_path, seed_files: { "config/database.yml" => database_yml })
        harness.gsubbed_files.select { |a| a.args.first == "config/database.yml" }
          .reduce(database_yml) { |yml, a| yml.gsub(a.args[1], a.args[2]) }
      end

      it "loads them as Ruby, leaving the cache database on SQL" do
        expect(patched_database_yml(postgres: true)).to eq(
          "  cache:\n    migrations_paths: db/cache_migrate\n" \
          "  queue:\n    migrations_paths: db/queue_migrate\n    schema_format: ruby\n" \
          "  cable:\n    migrations_paths: db/cable_migrate\n    schema_format: ruby\n"
        )
      end

      it "leaves other databases alone" do
        expect(patched_database_yml(postgres: false)).to eq(database_yml)
      end
    end

    it "installs Solid Cable over the default Redis config" do
      expect(install_commands({}, "config/cable.yml" => "adapter: redis\n")).to include(solid.last)
    end

    describe "the PostgreSQL + Sidekiq database.yml" do
      def production_config(gems)
        source = File.read(File.expand_path("../templates/database-pg-sidekiq.yml.erb", __dir__))
        Dir.mktmpdir do |dir|
          Dir.chdir(dir) do
            File.write("Gemfile", gems)
            context = Object.new
            context.define_singleton_method(:app_name) { "dummy_app" }
            rendered = ERB.new(source, trim_mode: "-").result(context.instance_eval { binding })
            YAML.safe_load(ERB.new(rendered).result, aliases: true).fetch("production")
          end
        end
      end

      it "has the databases Solid Cache and Solid Cable connect to" do
        config = production_config(gemfile)

        expect(config.keys).to eq(%w[primary cache cable])
        expect(config.dig("cache", "database")).to eq("dummy_app_production_cache")
        expect(config.dig("cable", "migrations_paths")).to eq("db/cable_migrate")
      end

      it "stays a single database without the Solid gems" do
        expect(production_config("")).to include("database" => "dummy_app_production")
      end
    end

    context "when the app was generated without those gems" do
      let(:gemfile) { %(# gem "solid_queue"\n) }

      it "runs no installers" do
        expect(install_commands).to be_empty
      end
    end
  end

  # ---------------------------------------------------------------------------
  describe "importmaps sub-option (Hotwire path)" do
    context "when using importmaps" do
      subject(:h) { run_template(react: false, importmaps: true) }

      it "copies the preview layout template" do
        expect(h.has_copied_file?("app/views/layouts/view_component_preview.html.erb")).to be true
        src = h.copied_files.find { |f| f[:dest] == "app/views/layouts/view_component_preview.html.erb" }
        expect(src[:src]).to eq("templates/view_component_preview.html.erb")
      end

      it "installs importmap when it has not been installed" do
        expect(h.commands).to include("bin/rails importmap:install")
      end
    end

    context "when using esbuild (not importmaps)" do
      subject(:h) { run_template(react: false, importmaps: false) }

      it "copies the preview layout template" do
        expect(h.has_copied_file?("app/views/layouts/view_component_preview.html.erb")).to be true
        src = h.copied_files.find { |f| f[:dest] == "app/views/layouts/view_component_preview.html.erb" }
        expect(src[:src]).to eq("templates/view_component_preview.html.erb")
      end

      it "does not install importmap" do
        expect(h.commands).not_to include("bin/rails importmap:install")
      end
    end

    context "when Rails generates esbuild and Tailwind via cssbundling-rails" do
      subject(:h) do
        harness = TemplateHarness.new(base_answers.merge(importmaps: false))
        harness.apply(template_path, seed_files: {
          "Gemfile" => "gem \"jsbundling-rails\"\ngem \"cssbundling-rails\"\n",
        })
        harness
      end

      it "does not run the tailwindcss-rails installer" do
        expect(h.has_command?("bin/rails tailwindcss:install")).to be false
      end

      it "leaves Procfile.dev to the JavaScript and CSS bundling installers" do
        expect(h.has_created_file?("Procfile.dev")).to be false
      end
    end
  end

  # ---------------------------------------------------------------------------
  # shadcn-ui option (Hotwire path only)
  # ---------------------------------------------------------------------------
  describe "shadcn-ui option" do
    context "when enabled (Hotwire path)" do
      subject(:h) { run_template(react: false, importmaps: true, shadcn: true) }

      it "adds shadcn-ui gem from fork" do
        gem_action = h.actions_of(:gem).find { |a| a.args.first == "shadcn-ui" }
        expect(gem_action).not_to be_nil
        expect(gem_action.options[:git]).to eq("https://github.com/jonathandean/shadcn-rails.git")
      end

      it "generates all shadcn-ui components in a single Rails runner" do
        runs = h.actions_of(:run).select { |a| a.args.first.include?("shadcn-ui") }
        expect(runs.size).to eq(1)
        command = Shellwords.split(runs.first.args.first)
        expect(command.take(2)).to eq(%w[bin/rails runner])
        expect(command.drop(3)).to eq(%w[
          accordion alert alert-dialog badge button card checkbox collapsible
          combobox command context-menu dialog dropdown-menu dropzone filter forms
          hover-card input label menubar navigation-menu popover progress radio-group
          scroll-area select separator sheet skeleton slider switch table tabs
          textarea toast toggle tooltip
        ])
        expect(h.generators.none? { |g| g.include?("shadcn-ui") }).to be true
      end

      it "aborts if shadcn-ui generation fails" do
        batch = h.actions_of(:run).find { |a| a.args.first.include?("shadcn-ui") }
        expect(batch.options).to include(abort_on_failure: true)
      end
    end

    context "when disabled (Hotwire path)" do
      subject(:h) { run_template(react: false, importmaps: true, shadcn: false) }

      it "does NOT add shadcn-ui gem" do
        expect(h).not_to have_gem("shadcn-ui")
      end

      it "does NOT run shadcn-ui generators" do
        expect(h.generators.none? { |g| g.include?("shadcn-ui") }).to be true
        expect(h).not_to have_command("shadcn-ui")
      end
    end

    context "when React is selected" do
      subject(:h) { run_template(react: true) }

      it "does NOT add shadcn-ui gem" do
        expect(h).not_to have_gem("shadcn-ui")
      end

      it "does NOT run shadcn-ui generators" do
        expect(h.generators.none? { |g| g.include?("shadcn-ui") }).to be true
        expect(h).not_to have_command("shadcn-ui")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Lograge option
  # ---------------------------------------------------------------------------
  describe "lograge option" do
    context "when enabled" do
      subject(:h) { run_template(lograge: true) }

      it "adds lograge gem" do
        expect(h).to have_gem("lograge")
      end

      it "enables lograge in production environment" do
        expect(h.has_environment?("lograge.enabled = true", env: "production")).to be true
      end
    end

    context "when disabled" do
      subject(:h) { run_template(lograge: false) }

      it "does NOT add lograge gem" do
        expect(h).not_to have_gem("lograge")
      end

      it "does NOT configure lograge" do
        expect(h.has_environment?("lograge")).to be false
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Sidekiq option
  # ---------------------------------------------------------------------------
  describe "Sidekiq option" do
    context "when enabled" do
      subject(:h) { run_template(sidekiq: true) }

      it "adds sidekiq gem" do
        expect(h).to have_gem("sidekiq")
      end

      it "does NOT add mission_control-jobs gem, which does not support Sidekiq" do
        expect(h).not_to have_gem("mission_control-jobs")
      end

      it "copies sidekiq initializer" do
        expect(h.has_copied_file?("config/initializers/sidekiq.rb")).to be true
      end

      describe "Redis configuration" do
        let(:redis_url) { "rediss://redis.example.test:6380/2" }
        let(:server_config) { double("Sidekiq server config") }
        let(:client_config) { double("Sidekiq client config") }

        around do |example|
          original_url = ENV["REDIS_URL"]
          ENV["REDIS_URL"] = redis_url
          example.run
        ensure
          ENV["REDIS_URL"] = original_url
        end

        before do
          sidekiq = stub_const("Sidekiq", double("Sidekiq", :default_job_options= => nil))
          allow(sidekiq).to receive(:configure_server).and_yield(server_config)
          allow(sidekiq).to receive(:configure_client).and_yield(client_config)
        end

        def expect_redis_url(url)
          [server_config, client_config].each do |config|
            expect(config).to receive(:redis=).with({
              url: url,
              ssl_params: { verify_mode: OpenSSL::SSL::VERIFY_NONE }
            })
          end

          initializer = h.copied_files.find { |file| file[:dest] == "config/initializers/sidekiq.rb" }
          load File.expand_path("../#{initializer.fetch(:src)}", __dir__)
        end

        it "passes REDIS_URL to Sidekiq's server and client" do
          expect_redis_url(redis_url)
        end

        context "without REDIS_URL" do
          let(:redis_url) { nil }

          it "uses the local Redis URL for the server and client" do
            expect_redis_url("redis://127.0.0.1:6379/0")
          end
        end
      end

      it "prepends sidekiq/web require to routes" do
        prepended = h.actions_of(:prepend_to_file).find { |a| a.args.first == "config/routes.rb" }
        expect(prepended).not_to be_nil
        expect(prepended.args[1]).to include("sidekiq/web")
      end

      it "adds admin sidekiq route that is only open in development" do
        route = h.routes.find { |r| r.include?("Sidekiq::Web") }
        expect(route).to include("Rails.env.development?")
      end

      it "does NOT add Mission Control route" do
        expect(h.has_route?("MissionControl::Jobs::Engine")).to be false
      end

      it "sets active_job queue_adapter to sidekiq" do
        expect(h.has_environment?("queue_adapter = :sidekiq")).to be true
      end

      it "replaces the Solid Queue adapter Rails writes to production.rb" do
        production_rb = "  config.active_job.queue_adapter = :solid_queue\n"
        h.gsubbed_files.each do |a|
          path, pattern, replacement = a.args
          production_rb = production_rb.gsub(pattern, replacement) if path == "config/environments/production.rb"
        end
        expect(production_rb).to eq("  config.active_job.queue_adapter = :sidekiq\n")
      end
    end

    context "when disabled (Solid Queue)" do
      subject(:h) { run_template(sidekiq: false) }

      it "does NOT add sidekiq gem" do
        expect(h).not_to have_gem("sidekiq")
      end

      it "adds mission_control-jobs gem automatically" do
        expect(h).to have_gem("mission_control-jobs")
      end

      it "adds Mission Control route" do
        expect(h.has_route?("MissionControl::Jobs::Engine")).to be true
      end

      it "does NOT configure sidekiq queue adapter" do
        expect(h.has_environment?("queue_adapter = :sidekiq")).to be false
      end

      it "leaves the production.rb queue adapter alone" do
        expect(h.gsubbed_files.map { |a| a.args.first }).not_to include("config/environments/production.rb")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Hashdiff option
  # ---------------------------------------------------------------------------
  describe "Hashdiff option" do
    context "when enabled" do
      subject(:h) { run_template(hashdiff: true) }

      it "adds hashdiff gem" do
        expect(h).to have_gem("hashdiff")
      end
    end

    context "when disabled" do
      subject(:h) { run_template(hashdiff: false) }

      it "does NOT add hashdiff gem" do
        expect(h).not_to have_gem("hashdiff")
      end
    end
  end

  # ---------------------------------------------------------------------------
  # bin/ci test step
  # ---------------------------------------------------------------------------
  describe "bin/ci test step" do
    it "runs Minitest by default" do
      ci = run_template(rspec: false).templated_content("bin/ci")
      expect(ci).to include('"test" => "bin/rails test"')
      expect(ci).to include("bin/ci --only test")
      expect(ci).not_to include("rspec")
    end

    it "runs RSpec when chosen" do
      ci = run_template(rspec: true).templated_content("bin/ci")
      expect(ci).to include('"rspec" => "bundle exec rspec"')
      expect(ci).to include("bin/ci --only rspec")
      expect(ci).not_to include("bin/rails test")
    end
  end

  # ---------------------------------------------------------------------------
  # RSpec option
  # ---------------------------------------------------------------------------
  describe "RSpec option" do
    context "when enabled" do
      subject(:h) { run_template(rspec: true) }

      it "adds rspec-rails gem in development/test group" do
        expect(h.gem_in_group?("rspec-rails", :development, :test)).to be true
      end

      it "generates rspec:install" do
        expect(h.has_generator?("rspec:install")).to be true
      end

      it "inserts FactoryBot configuration into rails_helper" do
        fb_insert = h.inserted_files.find { |a| a.args.first.to_s.include?("rails_helper.rb") }
        expect(fb_insert).not_to be_nil
        expect(fb_insert.args[1]).to include("FactoryBot::Syntax::Methods")
      end
    end

    context "when disabled" do
      subject(:h) { run_template(rspec: false) }

      it "does NOT add rspec-rails gem" do
        expect(h).not_to have_gem("rspec-rails")
      end

      it "does NOT generate rspec:install" do
        expect(h.has_generator?("rspec:install")).to be false
      end
    end
  end

  # ---------------------------------------------------------------------------
  # PostgreSQL option
  # ---------------------------------------------------------------------------
  describe "PostgreSQL option" do
    context "when enabled (without Sidekiq)" do
      subject(:h) { run_template(postgres: true, sidekiq: false) }

      it "sets schema_format to :sql" do
        expect(h.has_environment?("schema_format = :sql")).to be true
      end

      it "configures UUID primary keys via generators" do
        expect(h.has_environment?("primary_key_type: :uuid")).to be true
      end

      it "generates enable_postgres_uuid_support migration" do
        expect(h.has_generator?("migration enable_postgres_uuid_support")).to be true
      end

      it "adds strong_migrations" do
        expect(h).to have_gem("strong_migrations")
        expect(h.has_generator?("strong_migrations:install")).to be true
      end

      it "inserts implicit_order_column into ApplicationRecord" do
        ar_insert = h.inserted_files.find { |a| a.args.first.to_s.include?("application_record.rb") }
        expect(ar_insert).not_to be_nil
        expect(ar_insert.args[1]).to include("implicit_order_column")
      end

      it "does NOT use the database-pg-sidekiq template" do
        expect(h.templated_content("config/database.yml")).to be_nil
      end
    end

    context "when enabled with Sidekiq" do
      subject(:h) { run_template(postgres: true, sidekiq: true) }

      def apply_substitutions(path, content)
        h.gsubbed_files.each do |action|
          target, pattern, replacement = action.args
          content = content.gsub(pattern, replacement) if target == path
        end
        content
      end

      it "uses the database-pg-sidekiq.yml.erb template for database.yml" do
        tmpl = h.templated_files.find { |f| f[:dest] == "config/database.yml" }
        expect(tmpl).not_to be_nil
        expect(tmpl[:src]).to include("database-pg-sidekiq.yml.erb")
      end

      it "keeps Sidekiq as the production adapter without a Solid Queue connection" do
        production_rb = <<~RUBY
          Rails.application.configure do
            config.active_job.queue_adapter = :solid_queue
            config.solid_queue.connects_to = { database: { writing: :queue } }
          end
        RUBY

        expect(apply_substitutions("config/environments/production.rb", production_rb)).to eq(<<~RUBY)
          Rails.application.configure do
            config.active_job.queue_adapter = :sidekiq
          end
        RUBY
      end

      it "removes a multiline Solid Queue connection without changing following config" do
        production_rb = <<~RUBY
          Rails.application.configure do
            config.solid_queue.connects_to = {
              database: {
                writing: :queue
              }
            }
            config.cache_store = :solid_cache_store
          end
        RUBY

        expect(apply_substitutions("config/environments/production.rb", production_rb)).to eq(<<~RUBY)
          Rails.application.configure do
            config.cache_store = :solid_cache_store
          end
        RUBY
      end

      it "does not edit Puma configuration when it is absent" do
        expect(h.gsubbed_files.map { |action| action.args.first }).not_to include("config/puma.rb")
      end

      it "does not edit Kamal configuration when it is absent" do
        expect(h.gsubbed_files.map { |action| action.args.first }).not_to include("config/deploy.yml")
      end

      context "with Kamal configuration" do
        subject(:h) { run_template({ postgres: true, sidekiq: true }, { "config/deploy.yml" => deploy_yml }) }

        let(:deploy_yml) do
          <<~YAML
            env:
              secret:
                - RAILS_MASTER_KEY
              clear:
                SOLID_QUEUE_IN_PUMA: true
                # WEB_CONCURRENCY: 2

            aliases:
              logs: app logs -f
          YAML
        end

        it "removes the deploy flag without leaving a null clear mapping" do
          deploy = YAML.safe_load(apply_substitutions("config/deploy.yml", deploy_yml))

          expect(deploy.fetch("env")).to eq("secret" => ["RAILS_MASTER_KEY"])
        end

        it "preserves other environment variables" do
          configured = deploy_yml.sub("# WEB_CONCURRENCY", "WEB_CONCURRENCY")
          deploy = YAML.safe_load(apply_substitutions("config/deploy.yml", configured))

          expect(deploy.dig("env", "clear")).to eq("WEB_CONCURRENCY" => 2)
        end

        it "preserves variables after a whitespace-only line" do
          configured = deploy_yml.sub("    # WEB_CONCURRENCY", "    \n    WEB_CONCURRENCY")
          deploy = YAML.safe_load(apply_substitutions("config/deploy.yml", configured))

          expect(deploy.dig("env", "clear")).to eq("WEB_CONCURRENCY" => 2)
        end

        it "comments out an empty clear mapping with an inline comment" do
          configured = deploy_yml.sub("clear:", "clear: # Public environment")
          rewritten = apply_substitutions("config/deploy.yml", configured)

          expect(YAML.safe_load(rewritten).fetch("env")).to eq("secret" => ["RAILS_MASTER_KEY"])
          expect(rewritten).to include("  # clear: # Public environment")
        end
      end
    end

    context "when disabled" do
      subject(:h) { run_template(postgres: false) }

      it "does NOT set schema_format to :sql" do
        expect(h.has_environment?("schema_format")).to be false
      end

      it "does NOT configure UUID primary keys" do
        expect(h.has_environment?("primary_key_type")).to be false
      end

      it "does NOT generate postgres migration" do
        expect(h.has_generator?("migration enable_postgres_uuid_support")).to be false
      end

      it "does NOT add strong_migrations" do
        expect(h).not_to have_gem("strong_migrations")
        expect(h.has_generator?("strong_migrations:install")).to be false
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Auth0 option
  # ---------------------------------------------------------------------------
  describe "Auth0 option" do
    let(:auth0_answers) do
      {
        auth0: true,
        auth0_client_id: "test-client-id",
        auth0_client_secret: "test-secret",
        auth0_domain: "test.auth0.com",
        guest: false,
      }
    end

    context "when enabled (without guest)" do
      subject(:h) { run_template(auth0_answers) }

      it "adds omniauth-auth0 gem" do
        expect(h).to have_gem("omniauth-auth0")
      end

      it "adds omniauth-rails_csrf_protection gem" do
        expect(h).to have_gem("omniauth-rails_csrf_protection")
      end

      it "appends Auth0 env vars to .env" do
        env_append = h.appended_files.find { |a| a.args.first == ".env" }
        expect(env_append).not_to be_nil
        expect(env_append.args[1]).to include("AUTH0_CLIENT_ID")
        expect(env_append.args[1]).to include("test-client-id")
      end

      it "copies auth0 initializer" do
        expect(h.has_copied_file?("config/initializers/auth0.rb")).to be true
      end

      it "copies auth0 controller" do
        expect(h.has_copied_file?("app/controllers/auth0_controller.rb")).to be true
      end

      it "copies require_login concern" do
        expect(h.has_copied_file?("app/controllers/concerns/require_login.rb")).to be true
      end

      it "adds auth0 callback/failure/logout routes" do
        expect(h.has_route?("auth0/callback")).to be true
        expect(h.has_route?("auth/failure")).to be true
        expect(h.has_route?("auth/logout")).to be true
      end

      it "inserts helper_method and current_user into ApplicationController" do
        ac_insert = h.inserted_files.find { |a| a.args.first.to_s.include?("application_controller.rb") }
        expect(ac_insert).not_to be_nil
        expect(ac_insert.args[1]).to include("current_user")
        expect(ac_insert.args[1]).to include("logged_in?")
      end

      it "generates User model" do
        expect(h.has_generator?("model User")).to be true
      end

      it "uses a string primary key and generates UUIDs for SQLite users" do
        expect(h.inserted_files).to include(
          have_attributes(args: [anything, ", id: :string"], options: { after: "create_table :users" }),
          have_attributes(args: ["app/models/user.rb", include("SecureRandom.uuid")])
        )
      end

      it "generates User controller" do
        expect(h.has_generator?("controller User show")).to be true
      end

      it "inserts RequireLogin into user controller" do
        rl_insert = h.inserted_files.find do |a|
          a.args.first.to_s.include?("user_controller.rb") &&
            a.args[1].to_s.include?("RequireLogin")
        end
        expect(rl_insert).not_to be_nil
      end

      it "does NOT add guest_login method when guest is declined" do
        guest_insert = h.inserted_files.find do |a|
          a.args[1].to_s.include?("guest_login")
        end
        expect(guest_insert).to be_nil
      end

      it "does NOT add guest_login route when guest is declined" do
        expect(h.has_route?("guest_login")).to be false
      end

      it "adds a unique index on auth0_id" do
        expect(h.inserted_files.map { |a| a.args[1] }).to include(
          a_string_including("t.string :auth0_id, null: false, index: { unique: true }")
        )
      end

      it "requires ostruct in ApplicationController for current_user_info" do
        prepend = h.actions_of(:prepend_to_file).find { |a| a.args.first == "app/controllers/application_controller.rb" }
        expect(prepend).not_to be_nil
        expect(prepend.args[1]).to include('require "ostruct"')
      end

      it "writes a Minitest UserControllerTest covering unauthenticated and authenticated requests" do
        h_with_test = TemplateHarness.new(base_answers.merge(auth0_answers))
        h_with_test.apply(template_path, seed_files: { "test/controllers/user_controller_test.rb" => "" })
        created = h_with_test.actions_of(:create_file).find { |a| a.args.first == "test/controllers/user_controller_test.rb" }
        expect(created).not_to be_nil
        expect(created.args[1]).to include("assert_redirected_to root_url")
        expect(created.args[1]).to include("OmniAuth.config.test_mode = true")
        expect(created.args[1]).to include("assert_response :success")
        expect(h_with_test.has_created_file?("spec/requests/user_spec.rb")).to be false
      end

      it "does NOT create test/controllers/user_controller_test.rb when no Minitest file was generated" do
        expect(h.has_created_file?("test/controllers/user_controller_test.rb")).to be false
      end
    end

    context "when enabled with RSpec" do
      subject(:h) { run_template(auth0_answers.merge(rspec: true)) }

      it "writes an RSpec User request spec covering unauthenticated and authenticated requests" do
        created = h.actions_of(:create_file).find { |a| a.args.first == "spec/requests/user_spec.rb" }
        expect(created).not_to be_nil
        expect(created.args[1]).to include("redirect_to(root_path)")
        expect(created.args[1]).to include("OmniAuth.config.test_mode = true")
        expect(created.args[1]).to include("have_http_status(:success)")
        expect(h.has_created_file?("test/controllers/user_controller_test.rb")).to be false
      end
    end

    context "when enabled with Minitest and --skip-test" do
      subject(:h) do
        harness = TemplateHarness.new(base_answers.merge(auth0_answers.merge(rspec: false)), skip_test: true)
        harness.apply(template_path, seed_files: { "test/controllers/user_controller_test.rb" => "" })
        harness
      end

      it "does NOT create test/controllers/user_controller_test.rb" do
        expect(h.has_created_file?("test/controllers/user_controller_test.rb")).to be false
      end
    end

    context "when enabled with guest users" do
      subject(:h) { run_template(auth0_answers.merge(guest: true)) }

      it "inserts guest? method into User model" do
        guest_insert = h.inserted_files.find do |a|
          a.args.first.to_s.include?("app/models/user.rb") &&
            a.args[1].to_s.include?("guest?")
        end
        expect(guest_insert).not_to be_nil
      end

      it "inserts guest_login method into auth0 controller" do
        gl_insert = h.inserted_files.find do |a|
          a.args.first.to_s.include?("auth0_controller.rb") &&
            a.args[1].to_s.include?("guest_login")
        end
        expect(gl_insert).not_to be_nil
      end

      it "adds guest_login route" do
        expect(h.has_route?("guest_login")).to be true
      end

      it "adds a unique index on the nullable auth0_id" do
        expect(h.inserted_files.map { |a| a.args[1] }).to include(
          a_string_including("t.string :auth0_id, null: true, index: { unique: true }")
        )
      end

      it "sets auth0_id null: true in migration (allows null for guests)" do
        migration_inserts = h.inserted_files.select { |a| a.args[1].to_s.include?("auth0_id") }
        auth0_id_insert = migration_inserts.find { |a| a.args[1].include?("null: true") }
        expect(auth0_id_insert).not_to be_nil
      end
    end

    context "when enabled with PostgreSQL" do
      subject(:h) { run_template(auth0_answers.merge(postgres: true)) }

      it "retains the native UUID primary key without a model-side default" do
        expect(h.inserted_files).to include(
          have_attributes(args: [anything, ", id: :uuid"], options: { after: "create_table :users" })
        )
        expect(h.inserted_files).not_to include(
          have_attributes(args: ["app/models/user.rb", include("SecureRandom.uuid")])
        )
      end
    end

    context "when enabled with guest users declined" do
      subject(:h) { run_template(auth0_answers.merge(guest: false)) }

      it "sets auth0_id null: false in migration (requires auth0_id)" do
        migration_inserts = h.inserted_files.select { |a| a.args[1].to_s.include?("auth0_id") }
        auth0_id_insert = migration_inserts.find { |a| a.args[1].include?("null: false") }
        expect(auth0_id_insert).not_to be_nil
      end
    end

    context "when disabled" do
      subject(:h) { run_template(auth0: false) }

      it "does NOT add omniauth gems" do
        expect(h).not_to have_gem("omniauth-auth0")
        expect(h).not_to have_gem("omniauth-rails_csrf_protection")
      end

      it "does NOT add auth0 routes" do
        expect(h.has_route?("auth0")).to be false
      end

      it "does NOT generate User model" do
        expect(h.has_generator?("model User")).to be false
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Ruby Native option
  # ---------------------------------------------------------------------------
  describe "Ruby Native option" do
    context "when enabled with Hotwire" do
      subject(:h) { run_template(ruby_native: true, react: false, importmaps: true) }

      it "adds ruby_native gem" do
        expect(h).to have_gem("ruby_native")
      end

      it "runs ruby_native:install generator" do
        expect(h.has_generator?("ruby_native:install")).to be true
      end

      it "creates config/ruby_native.yml with Home tab" do
        yml_file = h.actions_of(:create_file).find { |a| a.args.first == "config/ruby_native.yml" }
        expect(yml_file).not_to be_nil
        expect(yml_file.args[1]).to include("title: Home")
        expect(yml_file.args[1]).to include("path: /")
        expect(yml_file.args[1]).to include("icon: house")
      end

      it "does NOT include Inertia example tab" do
        yml_file = h.actions_of(:create_file).find { |a| a.args.first == "config/ruby_native.yml" }
        expect(yml_file.args[1]).not_to include("inertia-example")
      end

      it "adds viewport-fit=cover to layout" do
        gsubs = h.gsubbed_files.select { |a| a.args.first.include?("application.html.erb") }
        expect(gsubs.any? { |a| a.args[2].to_s.include?("viewport-fit=cover") }).to be true
      end

      it "adds Ruby Native stylesheet to layout" do
        inserts = h.inserted_files.select { |a| a.args.first.include?("application.html.erb") }
        expect(inserts.any? { |a| a.args[1].to_s.include?("stylesheet_link_tag :ruby_native") }).to be true
      end

      it "adds native_tabs_tag to layout" do
        inserts = h.inserted_files.select { |a| a.args.first.include?("application.html.erb") }
        expect(inserts.any? { |a| a.args[1].to_s.include?("native_tabs_tag") }).to be true
      end

      it "adds native-inset class to main content wrapper" do
        gsubs = h.gsubbed_files.select { |a| a.args.first.include?("application.html.erb") }
        expect(gsubs.any? { |a| a.args[2].to_s.include?("native-inset") }).to be true
      end

      it "adds native_navbar_tag to home page" do
        gsubs = h.gsubbed_files.select { |a| a.args.first.include?("home/index") }
        expect(gsubs.any? { |a| a.args[2].to_s.include?('native_navbar_tag("Home")') }).to be true
      end

      it "conditionally hides web heading with native_app?" do
        gsubs = h.gsubbed_files.select { |a| a.args.first.include?("home/index") }
        expect(gsubs.any? { |a| a.args[2].to_s.include?("native_app?") }).to be true
      end

      it "does NOT install @ruby-native/react npm package" do
        expect(h.has_command?("npm install @ruby-native/react")).to be false
      end

      it "does NOT add InertiaSupport concern" do
        inertia_insert = h.inserted_files.find { |a| a.args[1].to_s.include?("InertiaSupport") }
        expect(inertia_insert).to be_nil
      end
    end

    context "when enabled with React" do
      subject(:h) { run_template(ruby_native: true, react: true) }

      it "adds ruby_native gem" do
        expect(h).to have_gem("ruby_native")
      end

      it "installs @ruby-native/react npm package" do
        expect(h.has_command?("npm install @ruby-native/react")).to be true
      end

      it "adds InertiaSupport concern to ApplicationController" do
        inertia_insert = h.inserted_files.find do |a|
          a.args.first.to_s.include?("application_controller.rb") &&
            a.args[1].to_s.include?("RubyNative::InertiaSupport")
        end
        expect(inertia_insert).not_to be_nil
      end

      it "includes Inertia example tab in config" do
        yml_file = h.actions_of(:create_file).find { |a| a.args.first == "config/ruby_native.yml" }
        expect(yml_file.args[1]).to include("title: Example")
        expect(yml_file.args[1]).to include("path: /inertia-example")
        expect(yml_file.args[1]).to include("icon: sparkles")
      end

      it "does NOT add native-inset class (React uses its own layout)" do
        gsubs = h.gsubbed_files.select { |a| a.args.first.include?("application.html.erb") }
        expect(gsubs.none? { |a| a.args[2].to_s.include?("native-inset") }).to be true
      end
    end

    context "when enabled with Auth0" do
      subject(:h) do
        run_template(
          ruby_native: true,
          react: false,
          importmaps: true,
          auth0: true,
          auth0_client_id: "cid",
          auth0_client_secret: "csec",
          auth0_domain: "d.auth0.com",
          guest: false,
        )
      end

      it "includes Profile tab in config" do
        yml_file = h.actions_of(:create_file).find { |a| a.args.first == "config/ruby_native.yml" }
        expect(yml_file.args[1]).to include("title: Profile")
        expect(yml_file.args[1]).to include("path: /user/show")
        expect(yml_file.args[1]).to include("icon: person")
      end
    end

    context "when disabled" do
      subject(:h) { run_template(ruby_native: false) }

      it "does NOT add ruby_native gem" do
        expect(h).not_to have_gem("ruby_native")
      end

      it "does NOT run ruby_native:install generator" do
        expect(h.has_generator?("ruby_native:install")).to be false
      end

      it "does NOT create config/ruby_native.yml" do
        yml_file = h.actions_of(:create_file).find { |a| a.args.first == "config/ruby_native.yml" }
        expect(yml_file).to be_nil
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Git commit option
  # ---------------------------------------------------------------------------
  describe "git commit option" do
    context "when committing" do
      subject(:h) { run_template(git_commit: true) }

      it "stages and commits files" do
        expect(h.git_commands.any? { |a| a.args.any? { |arg| arg.is_a?(Hash) && arg[:add] } }).to be true
        expect(h.git_commands.any? { |a| a.args.any? { |arg| arg.is_a?(Hash) && arg[:commit] } }).to be true
      end
    end

    context "when declining commit" do
      subject(:h) { run_template(git_commit: false) }

      it "does NOT commit" do
        expect(h.git_commands.any? { |a| a.args.any? { |arg| arg.is_a?(Hash) && arg[:commit] } }).to be false
      end
    end
  end

  describe "--skip-git" do
    subject(:h) do
      harness = TemplateHarness.new(base_answers.merge(git_commit: true), skip_git: true)
      harness.apply(template_path)
      harness
    end

    it "does not append to .gitignore" do
      expect(h.appended_files.map { |action| action.args.first }).not_to include(".gitignore")
    end

    it "does not run any git commands" do
      expect(h.git_commands).to be_empty
    end
  end

  # ---------------------------------------------------------------------------
  # Gem group assignments
  # ---------------------------------------------------------------------------
  describe "gem group assignments" do
    subject(:h) { run_template(rspec: true) }

    it "places annotaterb in development group" do
      expect(h.gem_in_group?("annotaterb", :development)).to be true
    end

    it "places dotenv-rails in development & test group" do
      expect(h.gem_in_group?("dotenv-rails", :development, :test)).to be true
    end

    it "places factory_bot_rails in development & test group" do
      expect(h.gem_in_group?("factory_bot_rails", :development, :test)).to be true
    end

    it "places bundler-audit in development & test group" do
      expect(h.gem_in_group?("bundler-audit", :development, :test)).to be true
    end

    it "places rspec-rails in development & test group when rspec enabled" do
      expect(h.gem_in_group?("rspec-rails", :development, :test)).to be true
    end
  end

  # ---------------------------------------------------------------------------
  # bundler-audit duplicate guard (Rails 8.1 ships it by default)
  # ---------------------------------------------------------------------------
  describe "bundler-audit guard" do
    it "adds bundler-audit when the Gemfile does not already include it" do
      harness = TemplateHarness.new(base_answers)
      harness.apply(template_path, seed_files: { "Gemfile" => "source 'https://rubygems.org'\n" })
      expect(harness).to have_gem("bundler-audit")
    end

    it "does NOT add bundler-audit when the Gemfile already includes it" do
      harness = TemplateHarness.new(base_answers)
      harness.apply(template_path, seed_files: { "Gemfile" => "gem 'bundler-audit', require: false\n" })
      expect(harness.has_gem?("bundler-audit")).to be false
    end
  end

  # ---------------------------------------------------------------------------
  # Full combination: React + Postgres + Sidekiq + Auth0 + Guest + RSpec
  # ---------------------------------------------------------------------------
  describe "full React stack combination" do
    subject(:h) do
      run_template(
        react: true,
        lograge: true,
        sidekiq: true,
        hashdiff: true,
        auth0: true,
        auth0_client_id: "cid",
        auth0_client_secret: "csecret",
        auth0_domain: "dom.auth0.com",
        guest: true,
        rspec: true,
        postgres: true,
        ruby_native: false,
        git_commit: false,
      )
    end

    it "includes all expected gems" do
      %w[inertia_rails vite_rails lograge sidekiq hashdiff omniauth-auth0 rspec-rails].each do |g|
        expect(h).to have_gem(g), "expected gem #{g} to be present"
      end
    end

    it "does NOT include Hotwire-only gems" do
      %w[view_component lookbook].each do |g|
        expect(h).not_to have_gem(g), "expected gem #{g} to be absent"
      end
    end

    it "uses the database-pg-sidekiq template" do
      expect(h.templated_files.any? { |f| f[:dest] == "config/database.yml" }).to be true
    end

    it "configures postgres UUIDs" do
      expect(h.has_environment?("primary_key_type: :uuid")).to be true
    end

    it "configures sidekiq queue adapter" do
      expect(h.has_environment?("queue_adapter = :sidekiq")).to be true
    end

    it "configures lograge in production" do
      expect(h.has_environment?("lograge.enabled = true", env: "production")).to be true
    end

    it "sets up auth0 with guest login" do
      expect(h.has_route?("guest_login")).to be true
    end

    it "generates rspec:install" do
      expect(h.has_generator?("rspec:install")).to be true
    end
  end

  # ---------------------------------------------------------------------------
  # Full combination: Hotwire (esbuild) minimal
  # ---------------------------------------------------------------------------
  describe "minimal Hotwire stack (everything declined)" do
    subject(:h) do
      run_template(
        react: false,
        importmaps: false,
        lograge: false,
        sidekiq: false,
        hashdiff: false,
        auth0: false,
        rspec: false,
        postgres: false,
        ruby_native: false,
        git_commit: false,
      )
    end

    it "adds only unconditional + hotwire gems" do
      expect(h).to have_gem("view_component")
      expect(h).to have_gem("dry-struct")
      expect(h).to have_gem("mission_control-jobs")
      expect(h).not_to have_gem("lograge")
      expect(h).not_to have_gem("sidekiq")
      expect(h).not_to have_gem("hashdiff")
      expect(h).not_to have_gem("omniauth-auth0")
      expect(h).not_to have_gem("rspec-rails")
      expect(h).not_to have_gem("inertia_rails")
    end

    it "copies esbuild preview layout" do
      src = h.copied_files.find { |f| f[:dest] == "app/views/layouts/view_component_preview.html.erb" }
      expect(src[:src]).to eq("templates/view_component_preview.html.erb")
    end

    it "does not generate rspec:install or User model" do
      expect(h.has_generator?("rspec:install")).to be false
      expect(h.has_generator?("model User")).to be false
    end

    it "does not commit to git" do
      expect(h.git_commands.none? { |a| a.args.any? { |arg| arg.is_a?(Hash) && arg[:commit] } }).to be true
    end
  end

  # ---------------------------------------------------------------------------
  # Nav markup varies by stack
  # ---------------------------------------------------------------------------
  describe "home page navigation markup" do
    { "Hotwire" => false, "React" => true }.each do |stack, react|
      it "inserts the Auth0 User Info link inside the #{stack} navigation list" do
        h = run_template(react: react, auth0: true, guest: false,
          auth0_client_id: "", auth0_client_secret: "", auth0_domain: "")
        home_inserts = h.inserted_files.select { |a| a.args.first == "app/views/home/index.html.erb" }
        nav = home_inserts.find { |a| a.args[1].include?("<nav") }.args[1]
        link = home_inserts.find { |a| a.args[1].include?("User Info") }

        nav_with_link = nav.gsub(link.options.fetch(:after)) { |tag| tag + link.args[1] }
        expect(nav_with_link).to match(%r{<ul\b[^>]*>\s*<li><%= link_to "User Info", "/user/show" %></li>})
      end
    end

    context "with React stack" do
      subject(:h) { run_template(react: true, sidekiq: false) }

      it "inserts Inertia.js example link into home view" do
        nav_insert = h.inserted_files.find do |a|
          a.args.first.to_s.include?("home/index") &&
            a.args[1].to_s.include?("Inertia.js example")
        end
        expect(nav_insert).not_to be_nil
      end

      it "does NOT insert Lookbook link" do
        lookbook_insert = h.inserted_files.find do |a|
          a.args[1].to_s.include?("Lookbook")
        end
        expect(lookbook_insert).to be_nil
      end
    end

    context "with Hotwire stack" do
      subject(:h) { run_template(react: false, importmaps: true, sidekiq: false) }

      it "inserts Lookbook link into home view" do
        nav_insert = h.inserted_files.find do |a|
          a.args.first.to_s.include?("home/index") &&
            a.args[1].to_s.include?("Lookbook")
        end
        expect(nav_insert).not_to be_nil
      end
    end

    context "with Solid Queue (React)" do
      subject(:h) { run_template(react: true, sidekiq: false) }

      it "includes Jobs link in navigation (Mission Control)" do
        nav_insert = h.inserted_files.find do |a|
          a.args.first.to_s.include?("home/index") &&
            a.args[1].to_s.include?("Jobs")
        end
        expect(nav_insert).not_to be_nil
      end
    end

    context "with Sidekiq (React)" do
      subject(:h) { run_template(react: true, sidekiq: true) }

      it "includes Sidekiq link in navigation" do
        nav_insert = h.inserted_files.find do |a|
          a.args.first.to_s.include?("home/index") &&
            a.args[1].to_s.include?("Sidekiq")
        end
        expect(nav_insert).not_to be_nil
      end
    end

    context "with Solid Queue (Hotwire)" do
      subject(:h) { run_template(react: false, importmaps: true, sidekiq: false) }

      it "includes Jobs link in navigation (Mission Control)" do
        nav_insert = h.inserted_files.find do |a|
          a.args.first.to_s.include?("home/index") &&
            a.args[1].to_s.include?("Jobs")
        end
        expect(nav_insert).not_to be_nil
      end
    end

    context "with Sidekiq (Hotwire)" do
      subject(:h) { run_template(react: false, importmaps: true, sidekiq: true) }

      it "includes Sidekiq link in navigation" do
        nav_insert = h.inserted_files.find do |a|
          a.args.first.to_s.include?("home/index") &&
            a.args[1].to_s.include?("Sidekiq")
        end
        expect(nav_insert).not_to be_nil
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Auth0 + Hotwire specific UI inserts
  # ---------------------------------------------------------------------------
  describe "Auth0 Hotwire UI" do
    subject(:h) do
      run_template(
        react: false,
        importmaps: true,
        auth0: true,
        auth0_client_id: "cid",
        auth0_client_secret: "csec",
        auth0_domain: "d.auth0.com",
        guest: false,
      )
    end

    it "inserts login/logout buttons into home view" do
      btn_insert = h.inserted_files.find do |a|
        a.args.first.to_s.include?("home/index") &&
          a.args[1].to_s.include?("logged_in?")
      end
      expect(btn_insert).not_to be_nil
    end

    it "opts both Auth0 buttons out of Turbo" do
      home_insert = h.inserted_files.find do |a|
        a.args.first == "app/views/home/index.html.erb" &&
          a.args[1].include?("logged_in?")
      end

      expect(home_insert.args[1]).to include(
        "button_to 'Login', '/auth/auth0', method: :post, variant: :primary, data: { turbo: false }",
        "button_to 'Logout', '/auth/logout', method: :get, variant: :default, data: { turbo: false }",
      )
    end

    it "inserts User Info link" do
      user_link = h.inserted_files.find do |a|
        a.args.first.to_s.include?("home/index") &&
          a.args[1].to_s.include?("User Info")
      end
      expect(user_link).not_to be_nil
    end

    it "inserts user info display into user/show view" do
      user_info = h.inserted_files.find do |a|
        a.args.first.to_s.include?("user/show") &&
          a.args[1].to_s.include?("User Info")
      end
      expect(user_info).not_to be_nil
    end
  end

  # ---------------------------------------------------------------------------
  # PostgreSQL + no Sidekiq outputs a reminder
  # ---------------------------------------------------------------------------
  describe "PostgreSQL without Sidekiq" do
    subject(:h) { run_template(postgres: true, sidekiq: false) }

    it "does NOT use the database-pg-sidekiq template" do
      expect(h.templated_content("config/database.yml")).to be_nil
    end
  end

  # ---------------------------------------------------------------------------
  # Use-all-defaults mode
  # ---------------------------------------------------------------------------
  describe "use_defaults mode" do
    subject(:h) do
      harness = TemplateHarness.new(use_defaults: true)
      harness.apply(template_path)
      harness
    end

    it "selects Hotwire (not React)" do
      expect(h).not_to have_gem("inertia_rails")
      expect(h).to have_gem("view_component")
    end

    it "uses importmaps layout" do
      src = h.copied_files.find { |f| f[:dest] == "app/views/layouts/view_component_preview.html.erb" }
      expect(src[:src]).to eq("templates/view_component_preview.html.erb")
    end

    it "does not reinstall importmap over the Rails-generated Hotwire pins" do
      harness = TemplateHarness.new(use_defaults: true)
      harness.apply(template_path, seed_files: {
        "config/importmap.rb" => <<~RUBY,
          pin "application"
          pin "@hotwired/turbo-rails", to: "turbo.min.js"
          pin "@hotwired/stimulus", to: "stimulus.min.js"
          pin "@hotwired/stimulus-loading", to: "stimulus-loading.js"
          pin_all_from "app/javascript/controllers", under: "controllers"
        RUBY
        "app/javascript/application.js" => <<~JS
          import "@hotwired/turbo-rails"
          import "controllers"
        JS
      })

      expect(harness.commands).not_to include("bin/rails importmap:install")
    end

    it "enables lograge in production" do
      expect(h).to have_gem("lograge")
      expect(h.has_environment?("lograge.enabled = true", env: "production")).to be true
    end

    it "does NOT add Sidekiq (uses Solid Queue)" do
      expect(h).not_to have_gem("sidekiq")
    end

    it "adds Mission Control Jobs automatically (Solid Queue default)" do
      expect(h).to have_gem("mission_control-jobs")
    end

    it "does NOT add hashdiff" do
      expect(h).not_to have_gem("hashdiff")
    end

    it "does NOT add Auth0" do
      expect(h).not_to have_gem("omniauth-auth0")
    end

    it "uses Minitest (not RSpec)" do
      expect(h).not_to have_gem("rspec-rails")
    end

    it "uses SQLite (not PostgreSQL)" do
      expect(h.has_environment?("schema_format")).to be false
    end

    it "does NOT add strong_migrations (SQLite)" do
      expect(h).not_to have_gem("strong_migrations")
    end

    it "adds shadcn-ui" do
      expect(h).to have_gem("shadcn-ui")
    end

    it "adds Ruby Native" do
      expect(h).to have_gem("ruby_native")
    end

    it "uses Overmind" do
      expect(h).to have_gem("overmind")
      expect(h).not_to have_gem("foreman")
    end

    it "commits to git" do
      expect(h.git_commands.any? { |a| a.args.any? { |arg| arg.is_a?(Hash) && arg[:commit] } }).to be true
    end
  end

  # Custom matcher for readable specs
  RSpec::Matchers.define :have_gem do |expected|
    match do |harness|
      harness.has_gem?(expected)
    end
    failure_message do
      "expected template to add gem '#{expected}', but it was not found.\nGems added: #{actual.gems.sort.join(', ')}"
    end
    failure_message_when_negated do
      "expected template NOT to add gem '#{expected}', but it was found"
    end
  end
end
