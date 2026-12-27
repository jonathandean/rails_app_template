RSpec.describe "the generated Auth0 initializer" do
  let(:initializer) { File.expand_path("../templates/auth0.rb", __dir__) }
  let(:builder_class) { Class.new }
  let(:builder) { double("OmniAuth builder") }
  let(:middleware) { double("Rails middleware") }

  before do
    stub_const("Rails", double(application: double(config: double(middleware: middleware))))
    stub_const("OmniAuth", Module.new)
    stub_const("OmniAuth::Builder", builder_class)
    allow(middleware).to receive(:use).with(builder_class) do |_, &configure|
      builder.instance_eval(&configure)
    end
  end

  def expect_auth0_provider(client_id, client_secret, domain)
    expect(builder).to receive(:provider).with(
      :auth0, client_id, client_secret, domain,
      callback_path: "/auth/auth0/callback",
      authorize_params: { scope: "openid profile" }
    )
  end

  it "passes through the configured credentials" do
    stub_const("ENV", {
      "AUTH0_CLIENT_ID" => "test-client-id",
      "AUTH0_CLIENT_SECRET" => "test-secret",
      "AUTH0_DOMAIN" => "test.auth0.com"
    })
    expect_auth0_provider("test-client-id", "test-secret", "test.auth0.com")

    load initializer
  end

  it "passes nil credentials when all Auth0 variables are unset" do
    stub_const("ENV", {})
    expect_auth0_provider(nil, nil, nil)

    load initializer
  end

  it "passes through available values when the configuration is incomplete" do
    stub_const("ENV", { "AUTH0_CLIENT_ID" => "test-client-id", "AUTH0_DOMAIN" => "test.auth0.com" })
    expect_auth0_provider("test-client-id", nil, "test.auth0.com")

    load initializer
  end
end
