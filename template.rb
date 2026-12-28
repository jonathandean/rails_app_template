require "yaml"

# Append this template's directory to the generator's source paths instead of
# replacing them, so Rails' own templates (e.g. kamal-secrets.tt) remain findable.
def source_paths
  Array(super) + [__dir__]
end

# ---------------------------------------------------------------------------
# Prompt helpers
# ---------------------------------------------------------------------------
# When +use_defaults+ is true every question is silently answered with the
# default value so the generator can run completely hands-free.

def yes_default?(question, default:, use_defaults: false)
  return default if use_defaults
  hint = default ? "Y/n" : "y/N"
  response = ask("#{question} [#{hint}]")
  return default if response.strip.empty?
  response.strip.downcase.start_with?("y")
end

def ask_default(question, default: "", use_defaults: false)
  return default if use_defaults
  response = ask("#{question} [#{default}]")
  response.strip.empty? ? default : response.strip
end

def configured_database_adapter
  return unless File.exist?("config/database.yml")

  config = YAML.safe_load_file("config/database.yml", aliases: true)
  return unless config.is_a?(Hash)

  test = config["test"]
  primary = test["primary"] if test.is_a?(Hash)
  [primary, test, config["default"]].filter_map { |entry| entry["adapter"] if entry.is_a?(Hash) }.first
rescue Psych::Exception
  nil
end

# ---------------------------------------------------------------------------
# Configuration mode
# ---------------------------------------------------------------------------

use_defaults = yes?("Use all defaults without prompting? (y/N)")

# ---------------------------------------------------------------------------
# Questions
# ---------------------------------------------------------------------------

create_file ".env"

use_react = yes_default?("Do you want to use React via Inertia.js? If no, the Rails standard of Hotwire will be used, with the addition of ViewComponents.", default: false, use_defaults: use_defaults)
use_importmaps = false

if use_react
  gem "inertia_rails"
  gem "vite_rails"
  create_file "Procfile.dev", "vite: bin/vite dev\nweb: bin/rails server\n"
else
  use_cssbundling = File.exist?("Gemfile") && File.read("Gemfile").match?(/^\s*gem\s+["']cssbundling-rails["']/)

  # View components for portions of views with more complex logic
  gem "view_component"
  gem_group :development do
    # Easily preview ViewComponents
    gem "lookbook"
    gem "hotwire-spark"
  end

  route <<-EOS
    if Rails.env.development?
      mount Lookbook::Engine, at: "/lookbook"
    end
  EOS

  # ViewComponents
  create_file "app/components/.keep", ''
  # A layout for lookbook that loads tailwind for you, use it by adding `layout "view_component_preview"` to the preview controllers
  use_importmaps = yes_default?("Are you using importmaps? (Select no if using esbuild or other, yes if you made no selection or specified importmaps)", default: true, use_defaults: use_defaults)
  copy_file "templates/view_component_preview.html.erb", "app/views/layouts/view_component_preview.html.erb"

  create_file "Procfile.dev", "css: bin/rails tailwindcss:watch\nweb: bin/rails server\n" unless use_cssbundling
end

use_shadcn = false
unless use_react
  use_shadcn = yes_default?("Do you want to include shadcn-ui components? (https://github.com/jonathandean/shadcn-rails)", default: true, use_defaults: use_defaults)
  if use_shadcn
    gem "shadcn-ui", git: "https://github.com/jonathandean/shadcn-rails.git"
  end
end

lograge = yes_default?("Do you want to add and configure lograge to reduce Request logging to a single line in production?", default: true, use_defaults: use_defaults)
if lograge
  # Reduce Request logging to a single line in production
  gem "lograge"
end

has_active_record = File.exist?("config/database.yml")
sidekiq = yes_default?("Do you want to use Sidekiq and Redis for background jobs?", default: false, use_defaults: use_defaults)
# Mission Control Jobs does not support Sidekiq, so Sidekiq apps use Sidekiq Web instead
use_mission_control = !sidekiq && has_active_record
if sidekiq
  # Background jobs
  gem 'sidekiq'
elsif use_mission_control
  # Solid Queue is the default
  gem 'mission_control-jobs'
end

# Clean config and type safe/validatable structs
gem 'dry-configurable'
gem 'dry-struct'
gem 'dry-validation'

if yes_default?("Do you want hashdiff to compare the differences between hashes and arrays?", default: false, use_defaults: use_defaults)
  # Compare hashes and arrays
  gem 'hashdiff'
end

# CLI
gem 'pastel' # styling strings for printing in the terminal
gem 'thor' # used by `bin/cli` and it's commands
gem 'tty-option' # presenting options in an interactive CLI
gem 'tty-progressbar'

add_auth0 = yes_default?("Do you want to include authentication via Auth0?", default: false, use_defaults: use_defaults)
if add_auth0
  gem 'omniauth-auth0'
  gem 'omniauth-rails_csrf_protection' # prevents forged authentication requests
end

gem_group :development do
  # Auto-annotate files with schema and other info
  gem "annotaterb"
end

rspec = yes_default?("Do you want to use RSpec instead of minitest?", default: false, use_defaults: use_defaults)

gem_group :development, :test do
  # Ease of setting environment variables locally
  gem "dotenv-rails"
  if rspec
    # rspec for unit tests
    gem "rspec-rails"
  end
  # Factories over fixtures for tests
  gem "factory_bot_rails"
  # Patch-level verification for bundler.
  # Rails 8.1+ ships bundler-audit in the default Gemfile, so only add it when missing.
  gem 'bundler-audit' unless File.exist?("Gemfile") && File.read("Gemfile").include?("bundler-audit")
end

previews_dir = rspec ? 'spec' : 'test'

unless use_react
  # ViewComponent previews for lookbook
  create_file "#{previews_dir}/components/previews/.keep", ''
  # Configure ViewComponent preview path (Lookbook reads from this).
  # Rails 8.1 / ViewComponent 4.x use `view_component.previews.paths`
  # (the legacy `preview_paths` accessor returns nil).
  # Escape \#{Rails.root} so it's interpolated when development.rb loads,
  # not at template-eval time.
  environment "config.view_component.previews.paths << \"\#{Rails.root}/#{previews_dir}/components/previews\"", env: 'development'
end

is_using_postgres = yes_default?("Are you using PostgreSQL as your database?", default: false, use_defaults: use_defaults)

# strong_migrations is only useful for PostgreSQL and MySQL, not SQLite
if is_using_postgres
  gem 'strong_migrations'
end

if is_using_postgres && sidekiq
  # Use a version of `config/database.yml` with ENV var support built in for anyone who wants to override defaults locally
  template "templates/database-pg-sidekiq.yml.erb", "config/database.yml"
elsif is_using_postgres
  # TODO need another version of this for solid queue and env var support
  puts "Be sure to update your database.yml file"
end

add_ruby_native = yes_default?("Do you want to add Ruby Native for iOS and Android app support? (https://rubynative.com)", default: true, use_defaults: use_defaults)
if add_ruby_native
  gem "ruby_native"
end

unless options[:skip_git]
  # Do not commit local env var files to version control as they may have sensitive credentials or dev-only config
  append_to_file ".gitignore", <<~EOS

    # Local-only environment variables
    # See https://github.com/bkeepers/dotenv#should-i-commit-my-env-file
    .env.development.local
    .env.test.local
    .env.production.local
    .env.local
  EOS
end

# Create a command line interface runner for thor so you can run it as `bin/cli subcommand`
copy_file "templates/cli/cli.rb", "bin/cli"
copy_file "templates/cli/example_subcommand.rb", "app/cli/example_subcommand.rb"

# Create a runner for your tests by running `bin/ci` (ci standing for continuous integration).
# Rails 8.1+ ships its own bin/ci, so force-overwrite it with this template's version.
@rspec = rspec
template "templates/ci.rb.erb", "bin/ci", force: true

if sidekiq
  # Configure sidekiq
  copy_file 'templates/sidekiq.rb', "config/initializers/sidekiq.rb"
  # Use sidekiq for background jobs
  environment 'config.active_job.queue_adapter = :sidekiq'

  # Sidekiq Web UI
  prepend_to_file "config/routes.rb", <<-EOS

require 'sidekiq/web'
  EOS
  route <<-EOS
  namespace :admin do
    mount Sidekiq::Web => '/jobs', constraints: lambda {|request|
      # TODO authorize this before opening it outside development
      Rails.env.development?
    }
  end
  EOS
elsif use_mission_control
  route <<-EOS
    namespace :admin do
      mount MissionControl::Jobs::Engine, at: "/jobs"
    end
  EOS
end

# A place for plain old Ruby objects
copy_file "templates/application_service.rb", 'app/services/application_service.rb'

if use_react
  environment <<-'EOS'
    config.autoload_paths += %W[
      #{config.root}/app/services
      #{config.root}/lib
    ]
  EOS
else
  # Escape \#{config.root} so it remains literal in application.rb for
  # runtime interpolation; previews_dir is substituted now (template time).
  environment <<-EOS
    config.autoload_paths += %W[
      \#{config.root}/app/components
      \#{config.root}/#{previews_dir}/components/previews
      \#{config.root}/app/services
      \#{config.root}/lib
    ]
  EOS
end

if lograge
  # Enable lograge in the production environment
  environment 'config.lograge.enabled = true', env: 'production'
end

if is_using_postgres
  # Use the sql schema for advanced postgres support
  environment 'config.active_record.schema_format = :sql'
  # Use UUIDs for primary keys in postgres
  environment <<-'EOS'
      config.generators do |g|
        g.orm :active_record, primary_key_type: :uuid
      end
  EOS
end


# Easily use Dry::Types in Dry::Structs
initializer 'types.rb', <<-CODE
module Types
  include Dry.Types()
end
CODE

use_overmind = yes_default?("Do you want to use tmux enabled Overmind instead of Foreman for process management? *NIX only", default: true, use_defaults: use_defaults)
if use_overmind
  gem_group :development do
    gem "overmind"
  end
else
  gem_group :development do
    gem "foreman"
  end
end

ci_workflow = ".github/workflows/ci.yml"
if rspec && File.exist?(ci_workflow)
  workflow = File.read(ci_workflow)
  test_job = /^  test:\n.*?(?=^  \S|\z)/m
  unless workflow.match?(test_job)
    # Reuse Rails' test job when --skip-test omitted it, including its database service configuration.
    database = {
      "mysql2" => "mysql",
      "trilogy" => "trilogy",
      "postgresql" => "postgresql",
      "sqlite3" => "sqlite3"
    }.fetch(configured_database_adapter) { is_using_postgres ? "postgresql" : options[:database] }
    ci_options = options.merge(database: database, skip_test: false, skip_system_test: true, skip_active_record: !has_active_record)
    ci_generator = self.class.new([destination_root], ci_options, destination_root: destination_root)
    template "github/ci.yml", ci_workflow, force: true, context: ci_generator.instance_eval { binding } do |rails_workflow|
      "#{workflow.rstrip}\n\n#{rails_workflow[test_job]}"
    end
  end

  if has_active_record
    gsub_file ci_workflow, test_job do |job|
      next job unless job.match?(/^      postgres:\n        image: postgres$/)

      client_step = <<~'YAML'
        - name: Install matching PostgreSQL client
          shell: bash
          env:
            POSTGRES_SERVICE_ID: ${{ job.services.postgres.id }}
          run: |
            pg_major="$(docker exec "$POSTGRES_SERVICE_ID" printenv PG_MAJOR)"
            client="postgresql-client-$pg_major"
            sudo apt-get update
            if ! apt-cache show "$client" > /dev/null 2>&1; then
              . /etc/os-release
              sudo install -d /etc/apt/keyrings
              sudo curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc -o /etc/apt/keyrings/postgresql.asc
              echo "deb [signed-by=/etc/apt/keyrings/postgresql.asc] https://apt.postgresql.org/pub/repos/apt ${VERSION_CODENAME}-pgdg main" |
                sudo tee /etc/apt/sources.list.d/postgresql-client.list > /dev/null
              sudo apt-get update
            fi
            sudo apt-get install --no-install-recommends -y "$client"
            echo "/usr/lib/postgresql/$pg_major/bin" >> "$GITHUB_PATH"
      YAML
      job.sub(/^      - name: Run tests$/) { |step| client_step.gsub(/^(?=.)/, "      ") + "\n" + step }
    end
  end

  prepare_assets = !use_react && File.read("Gemfile").match?(/^\s*gem ["'](?:propshaft|sprockets-rails)["']/)
  gsub_file ci_workflow, /^        run: bin\/rails (?:db:test:prepare )?test(?: test:system)?$/ do
    tasks = []
    tasks << "db:prepare" if has_active_record
    tasks << "assets:precompile" if prepare_assets
    prepare = "bin/rails #{tasks.join(' ')} && " unless tasks.empty?
    "        run: #{prepare}bundle exec rspec"
  end
end

if use_react
  node_version = File.read(".node-version").strip if File.exist?(".node-version")
  node_version = "24" if node_version.to_s.empty?

  insert_into_file "bin/setup", "  system! \"npm\", \"ci\"\n",
    after: "  system(\"bundle check\") || system!(\"bundle install\")\n"

  test_step = /^      - name: Run (?:tests|System Tests)$/
  if File.exist?(ci_workflow) && File.read(ci_workflow).match?(test_step)
    insert_into_file ci_workflow, <<~YAML.gsub(/^(?=.)/, "      ") + "\n", before: test_step
      - name: Set up Node
        uses: actions/setup-node@v4
        with:
          node-version: #{node_version.inspect}
          cache: npm

      - name: Install npm dependencies
        run: npm ci
    YAML
  end

  if File.exist?("Dockerfile")
    docker_node_version = node_version[/\Av?(\d+(?:\.\d+){0,2})\z/, 1] || "24"
    insert_into_file "Dockerfile", " libssl-dev", after: /^    apt-get install --no-install-recommends -y .*\blibyaml-dev\b/
    insert_into_file "Dockerfile", <<~DOCKER, after: /^ARG RUBY_VERSION=.*\n/
      ARG NODE_VERSION=#{docker_node_version}
      FROM docker.io/library/node:${NODE_VERSION}-bookworm-slim AS node

    DOCKER
    insert_into_file "Dockerfile", <<~DOCKER, before: "# Copy application code\n"
      COPY --from=node /usr/local/ /opt/node/
      ENV PATH=/opt/node/bin:$PATH
      COPY package.json package-lock.json ./
      RUN npm ci --include=dev

    DOCKER
    insert_into_file "Dockerfile", "RUN rm -rf node_modules\n\n", before: "# Final stage for app image\n"
  end
end

after_bundle do
  # `rails new --skip-bundle` adds these gems to the Gemfile but never runs their installers
  app_uses = ->(name) { File.exist?("Gemfile") && File.read("Gemfile").match?(/^\s*gem ["']#{name}["']/) }

  # Define root before inertia:install so it skips adding a duplicate root 'inertia_example#index'.
  route 'root to: "home#index"'

  # Rails runs `solid_queue:install` after the template body, which hardcodes :solid_queue in production.rb and
  # overrides the adapter set in application.rb
  if sidekiq
    gsub_file "config/environments/production.rb", "config.active_job.queue_adapter = :solid_queue", "config.active_job.queue_adapter = :sidekiq"

    if is_using_postgres
      # The Sidekiq PostgreSQL configuration has no queue database.
      gsub_file "config/environments/production.rb",
        /^([ \t]*)config\.solid_queue\.connects_to[ \t]*=[ \t]*(?:\{[ \t]*(?:#[^\n]*)?\n(?m:.*?)^\1\}[ \t]*(?:#[^\n]*)?|[^\n]*)\n/, ""
      if File.exist?("config/puma.rb")
        gsub_file "config/puma.rb", /^(?:# Run the Solid Queue supervisor.*\n)?plugin :solid_queue.*\n\n?/, ""
      end
      if File.exist?("config/deploy.yml")
        gsub_file "config/deploy.yml", /^(?:    # Run the Solid Queue Supervisor.*\n    # When you start using multiple servers.*\n)?    SOLID_QUEUE_IN_PUMA:.*\n\n?/, ""
        # Kamal requires a mapping for env.clear if the key is present.
        gsub_file "config/deploy.yml", /^  (clear:[ \t]*(?:#.*)?\n)(?=(?:[ \t]*(?:#.*)?\n)*+(?! {3,}\S))/, "  # \\1"
      end
    end
  end

  # This needs to be first or all other run/generate commands will fail with "No such file or directory [...]config/vite.json"
  if use_react
    run "vite install"
    run "npm i vite-plugin-rails"
    generate "inertia:install --framework=react --typescript --vite --tailwind --no-interactive"
    # https://vite-ruby.netlify.app/guide/plugins.html#rails
    # https://github.com/ElMassimo/vite_ruby/tree/main/vite-plugin-rails
    gsub_file "vite.config.ts", "import RubyPlugin from 'vite-plugin-ruby'", "import ViteRails from 'vite-plugin-rails'"
    gsub_file "vite.config.ts", "RubyPlugin()", "ViteRails()"
  else
    run "bin/rails tailwindcss:install" unless use_cssbundling

    if use_importmaps && !File.exist?("config/importmap.rb")
      run "bin/rails importmap:install"

      if app_uses.("turbo-rails") && !File.exist?("app/javascript/controllers/index.js")
        run "bin/rails turbo:install stimulus:install"
      end
    end

    if use_shadcn
      components = %w[
        accordion alert alert-dialog badge button card checkbox collapsible
        combobox command context-menu dialog dropdown-menu dropzone filter forms
        hover-card input label menubar navigation-menu popover progress radio-group
        scroll-area select separator sheet skeleton slider switch table tabs
        textarea toast toggle tooltip
      ]
      install_components = <<~RUBY
        Rails.application.load_generators
        ARGV.each do |component|
          Rails::Generators.invoke("shadcn-ui", [component], behavior: :invoke, destination_root: Rails.root)
        end
      RUBY
      run "bin/rails runner '#{install_components}' #{components.join(" ")}", abort_on_failure: true
    end
  end

  if app_uses.("solid_cache") && !File.exist?("config/cache.yml")
    run "bin/rails solid_cache:install"
  end
  # Sidekiq is the job backend when chosen; installing Solid Queue would override it in production
  if app_uses.("solid_queue") && !sidekiq && !File.exist?("config/queue.yml")
    run "bin/rails solid_queue:install"
  end
  # Checks cable.yml because single-database apps move db/cable_schema.rb into a migration
  if app_uses.("solid_cable") && !(File.exist?("config/cable.yml") && File.read("config/cable.yml").include?("solid_cable"))
    run "bin/rails solid_cable:install"
  end

  # Solid Queue and Solid Cable only ship Ruby schemas, which `db:prepare` ignores under the SQL format
  if is_using_postgres && File.exist?("config/database.yml")
    gsub_file "config/database.yml", /^( +)migrations_paths: db\/(?:queue|cable)_migrate\n(?! +schema_format:)/, "\\0\\1schema_format: ruby\n"
  end

  if rspec
    # Setup rspec
    generate "rspec:install"
    insert_into_file "spec/rails_helper.rb", "\n  config.include FactoryBot::Syntax::Methods", after: "RSpec.configure do |config|"
    unless has_active_record
      gsub_file "spec/rails_helper.rb",
        /^  ActiveRecord::Migration\.maintain_test_schema!$/,
        "  ActiveRecord::Migration.maintain_test_schema! if defined?(ActiveRecord::Migration)"
      gsub_file "spec/rails_helper.rb", /^  # config.use_active_record = false$/, "  config.use_active_record = false"
    end
  end

  if is_using_postgres
    generate "strong_migrations:install"
  end

  # Setup annotate
  generate "annotate_rb:install"
  generate "annotate_rb:update_config"

  # Example pages
  generate "controller Home index"
  gsub_file "spec/requests/home_spec.rb", /\n\nend\n\z/, "\nend\n" if rspec && File.exist?("spec/requests/home_spec.rb")

  jobs_label = use_mission_control ? "Jobs" : ("Sidekiq" if sidekiq)
  nav_markup = if use_react
 <<-EOS
    <!-- TailwindCSS is loaded in Inertia.js/React pages, but not here -->
    <nav style="margin: 2rem">
      <h2 style="font-weight: 600; font-size: 1.5rem">Navigation</h2>
      <ul style="margin-top: 1rem">
        <li><%= link_to('Inertia.js example', '/inertia-example', style: 'text-decoration: underline') %></li>
        #{"<li><%= link_to('#{jobs_label}', '/admin/jobs', style: 'text-decoration: underline') %></li>" if jobs_label}
      </ul>
    </nav>
EOS
  else
 <<-EOS
    <nav class="p-8">
      <h2 class="font-semibold text-xl">Navigation</h2>
      <ul class="mt-4">
        <li><%= link_to("Lookbook (ViewComponent Previews)", "/lookbook") %></li>
        #{"<li><%= link_to('#{jobs_label}', '/admin/jobs') %></li>" if jobs_label}
      </ul>
    </nav>
EOS
  end
    insert_into_file "app/views/home/index.html.erb", nav_markup, before: "</div>"

  unless use_react
    flash_markup = <<-EOS
  
      <% flash.each do |key, message| %>
        <div class="container mx-auto mt-8 px-5">
          <p><%= key %>: <%= message %></p>
        </div>
      <% end %>
EOS
    insert_into_file "app/views/layouts/application.html.erb", flash_markup, after: "<body>"
  end

  if is_using_postgres
    generate "migration enable_postgres_uuid_support"
    migration_filename = Dir['db/migrate/*_enable_postgres_uuid_support.rb'].first
    insert_into_file migration_filename, "\n    enable_extension 'pgcrypto'", after: "def change"
    insert_into_file "app/models/application_record.rb", "\n  self.implicit_order_column = :created_at", after: "primary_abstract_class"
  end

  if add_auth0
    auth0_client_id = ask_default("What is your Auth0 Client ID? (leave blank to add to .env later)", default: "", use_defaults: use_defaults)
    auth0_client_secret = ask_default("What is your Auth0 Client Secret? (leave blank to add to .env later)", default: "", use_defaults: use_defaults)
    auth0_domain = ask_default("What is your Auth0 Domain? (leave blank to add to .env later)", default: "", use_defaults: use_defaults)

    append_to_file ".env", <<-EOS
AUTH0_CLIENT_ID="#{auth0_client_id}"
AUTH0_CLIENT_SECRET="#{auth0_client_secret}"
AUTH0_DOMAIN="#{auth0_domain}"
    EOS

    copy_file 'templates/auth0.rb', "config/initializers/auth0.rb"
    route <<-EOS
    get "/auth/auth0/callback", to: "auth0#callback"
    get "/auth/failure", to: "auth0#failure"
    get "/auth/logout", to: "auth0#logout"
    EOS
    copy_file "templates/auth0_controller.rb", "app/controllers/auth0_controller.rb"
    copy_file "templates/require_login.rb", "app/controllers/concerns/require_login.rb"
    application_controller_code = <<-EOS

  helper_method :current_user, :current_user_info, :logged_in?

  protected

  def logged_in?
    current_user.present?
  end

  def current_user
    @current_user ||= User.find_by(id: session[:user_id])
  end

  def current_user_info
    @current_user_info ||= OpenStruct.new session[:user_info]
  end
    EOS
    prepend_to_file "app/controllers/application_controller.rb", "require \"ostruct\"\n\n"
    insert_into_file "app/controllers/application_controller.rb", application_controller_code, after: "ActionController::Base"


    generate "model User"
    gsub_file "spec/factories/users.rb", /^[ \t]*\n/, "" if File.exist?("spec/factories/users.rb")
    migration_filename = Dir['db/migrate/*_create_users.rb'].first
    allow_guest_users = yes_default?("Do you want to support guest user accounts?", default: false, use_defaults: use_defaults)
    migration_code = "      t.string :auth0_id, null: #{allow_guest_users}, index: { unique: true }\n"
    if is_using_postgres
      insert_into_file migration_filename, ", id: :uuid", after: "create_table :users"
    else
      insert_into_file migration_filename, ", id: :string", after: "create_table :users"
      insert_into_file "app/models/user.rb", "\n  before_create { self.id ||= SecureRandom.uuid }", after: "ApplicationRecord"
    end
    insert_into_file migration_filename, migration_code, before: /^ +t\.timestamps/
    if allow_guest_users
      guest_method = <<-EOS

  def guest?
    auth0_id.blank?
  end
EOS
      insert_into_file "app/models/user.rb", guest_method, after: "ApplicationRecord"

      guest_login_method = <<-EOS
  def guest_login
    user = User.create!
    session[:user_id] = user.id

    flash.notice = "You are now logged in as a guest! If you log out or change devices all data will be lost"
    redirect_to root_path
  end

EOS
      insert_into_file "app/controllers/auth0_controller.rb", guest_login_method, before: "  def failure"
      route 'post "/auth/guest_login", to: "auth0#guest_login", as: "guest_login"'
    end

    # Example pages/controllers
    generate "controller User show"
    require_login_code = <<-EOS

  include RequireLogin
    EOS
    insert_into_file "app/controllers/user_controller.rb", require_login_code, after: "ApplicationController"
    if rspec
      create_file "spec/requests/user_spec.rb", <<~RUBY, force: true
        require "rails_helper"

        RSpec.describe "Users", type: :request do
          describe "GET /show" do
            context "when not logged in" do
              it "redirects to root" do
                get "/user/show"
                expect(response).to redirect_to(root_path)
              end
            end

            context "when logged in" do
              before do
                OmniAuth.config.test_mode = true
                OmniAuth.config.mock_auth[:auth0] = OmniAuth::AuthHash.new(
                  "extra" => { "raw_info" => { "sub" => "auth0|test-user" } }
                )
                get "/auth/auth0/callback"
              end

              after do
                OmniAuth.config.mock_auth[:auth0] = nil
                OmniAuth.config.test_mode = false
              end

              it "returns http success" do
                get "/user/show"
                expect(response).to have_http_status(:success)
              end
            end
          end
        end
      RUBY
    elsif !options[:skip_test] && File.exist?("test/controllers/user_controller_test.rb")
      create_file "test/controllers/user_controller_test.rb", <<~RUBY, force: true
        require "test_helper"

        class UserControllerTest < ActionDispatch::IntegrationTest
          test "redirects to root when not logged in" do
            get user_show_url
            assert_redirected_to root_url
          end

          test "should get show when logged in" do
            OmniAuth.config.test_mode = true
            OmniAuth.config.mock_auth[:auth0] = OmniAuth::AuthHash.new(
              "extra" => { "raw_info" => { "sub" => "auth0|test-user" } }
            )
            get "/auth/auth0/callback"

            get user_show_url
            assert_response :success
          ensure
            OmniAuth.config.mock_auth[:auth0] = nil
            OmniAuth.config.test_mode = false
          end
        end
      RUBY
    end
    template_login_button_code = <<-EOS

  <% if logged_in? %>
    <p class="pt-6">
      <%= button_to 'Logout', '/auth/logout', method: :get, variant: :default, data: { turbo: false } %>
    </p>
  <% else %>
    <p class="pt-6">
      <%= button_to 'Login', '/auth/auth0', method: :post, variant: :primary, data: { turbo: false } %>
    </p>
  <% end %>

    EOS
    insert_into_file "app/views/home/index.html.erb", template_login_button_code, after: "<p>Find me in app/views/home/index.html.erb</p>"
    user_link_code = <<-EOS
        <li><%= link_to "User Info", "/user/show" %></li>
    EOS
    insert_into_file "app/views/home/index.html.erb", user_link_code, after: /<ul(?:\s[^>]*)?>\n/
    user_info_code = <<-EOS

  <div class="mt-8">
    <h2 class="font-semibold text-xl">User Info</h2>
    <dl>
      <% current_user_info.each_pair.each do |key, value| %>
        <dt class="font-semibold"><%= key %></dt>
        <dd><%= value %></dd>
      <% end %>
    </dl>
  </div>
  <nav class="mt-8">
    <%= link_to "Back", "/" %>
  </nav>
    EOS
    insert_into_file "app/views/user/show.html.erb", user_info_code, after: "<p>Find me in app/views/user/show.html.erb</p>"
  end

  if add_ruby_native
    generate "ruby_native:install"

    if use_react
      run "npm install @ruby-native/react"
      insert_into_file "app/controllers/application_controller.rb",
        "\n  include RubyNative::InertiaSupport",
        after: "ActionController::Base"
    end

    # Build tabs config customized to the demo pages
    ruby_native_yml = "appearance:\n  theme: auto\n  tint_color: \"#007AFF\"\n\n"
    ruby_native_yml += "tabs:\n"
    ruby_native_yml += "  - title: Home\n    path: /\n    icon: house\n"
    if use_react
      ruby_native_yml += "  - title: Example\n    path: /inertia-example\n    icon: sparkles\n"
    end
    if add_auth0
      ruby_native_yml += "  - title: Profile\n    path: /user/show\n    icon: person\n"
    end
    create_file "config/ruby_native.yml", ruby_native_yml, force: true

    # Layout: add viewport-fit=cover for safe area CSS variables
    gsub_file "app/views/layouts/application.html.erb",
      "width=device-width,initial-scale=1",
      "width=device-width,initial-scale=1,viewport-fit=cover"

    # Layout: add Ruby Native stylesheet
    insert_into_file "app/views/layouts/application.html.erb",
      "\n    <%= stylesheet_link_tag :ruby_native %>",
      after: "<%= csp_meta_tag %>"

    # Layout: add native tab bar
    insert_into_file "app/views/layouts/application.html.erb",
      "    <%= native_tabs_tag %>\n",
      before: "  </body>"

    unless use_react
      # Hotwire: add native-inset class to the main content wrapper for safe area spacing
      gsub_file "app/views/layouts/application.html.erb",
        '<main class="',
        '<main class="native-inset '
    end

    # Home page: add native navbar and conditionally hide web heading
    ruby_native_heading = <<~ERB
      <%= native_navbar_tag("Home") %>
      <% unless native_app? %>
      <h1>Home#index</h1>
      <% end %>
    ERB
    gsub_file "app/views/home/index.html.erb",
      "<h1>Home#index</h1>",
      ruby_native_heading.strip
  end

  unless options[:skip_git]
    git :init

    if yes_default?("Should we commit your empty app to git?", default: true, use_defaults: use_defaults)
      git add: '.'
      git commit: "-a -m 'Initial commit'"
    end
  end

  puts ""
  if sidekiq
    puts "WARNING: Sidekiq Web at /admin/jobs is only reachable in development. Add authorization checks to `config/routes.rb` before opening it in production."
  elsif use_mission_control
    puts "WARNING: add authorization checks to `config/routes.rb` for the Mission Control Jobs UI at /admin/jobs or remove it from the production environment."
  end
  puts ""
  puts "Next steps:"
  if is_using_postgres
    puts "cd #{app_name}"
    puts "createuser #{app_name} -s -d -P -r -h localhost -p 5432"
    puts "  (if your database host or port is different you will need to adjust the above)"
    puts "  (if you are using Postgres.app on Mac you may need a fully qualified path if you've not added the bin dir to your path, "
    puts"     such as: `/Applications/Postgres.app/Contents/Versions/17/bin/createuser #{app_name} -s -d -P -r -h localhost -p 5432`)"
  end

  if use_overmind
    run "bundle binstubs overmind"
    create_file "bin/dev", <<~SH, force: true
      #!/usr/bin/env sh

      bin/overmind start -f Procfile.dev
    SH
  else
    create_file "bin/dev", <<~SH, force: true
      #!/usr/bin/env sh

      bundle exec foreman start -f Procfile.dev
    SH
  end
  run "chmod +x bin/dev"

  puts "Setup and run dev environment:"
  puts "bin/setup"
end
