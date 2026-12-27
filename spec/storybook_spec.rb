RSpec.describe "storybook.rb" do
  let(:template_path) { File.expand_path("../storybook.rb", __dir__) }

  def run_template
    harness = TemplateHarness.new({})
    harness.apply(template_path)
    harness
  end

  subject(:h) { run_template }

  it "appends storybook entry to Procfile.dev" do
    appended = h.appended_files.find { |a| a.args.first == "Procfile.dev" }
    expect(appended).not_to be_nil
    expect(appended.args[1]).to include("storybook")
    expect(appended.args[1]).to include("npm run storybook")
  end

  it "runs npm create storybook" do
    expect(h.has_command?("npm create storybook@latest")).to be true
  end

  it "runs the installer before editing Procfile.dev" do
    expect(h.actions.map(&:type)).to eq([:run, :append_to_file])
  end

  it "aborts without editing Procfile.dev when the installer fails" do
    harness = TemplateHarness.new({})
    allow(harness).to receive(:run).with("npm create storybook@latest", abort_on_failure: true).and_raise(SystemExit.new(1))

    expect { harness.apply(template_path) }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
    expect(harness.appended_files).to be_empty
  end
end
