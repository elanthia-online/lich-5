# frozen_string_literal: true

require_relative '../../spec_helper'
require 'common/ubersuite_play'
require 'common/authentication/login_helpers'

RSpec.describe Lich::Common::UberSuitePlay do
  describe '.with_flags' do
    it 'adds the headless, Saga identity and startup-script flags' do
      expect(described_class.with_flags(['--gui'])).to eq(
        ['--gui', '--without-frontend', '--saga', '--start-scripts=ubersuite_webui_frontend']
      )
    end

    it 'keeps existing startup scripts in order and appends the frontend script once' do
      argv = ['--start-scripts=go2, repository,,ubersuite_webui_frontend', '--saga']

      expect(described_class.with_flags(argv)).to eq(
        ['--start-scripts=go2,repository,ubersuite_webui_frontend', '--saga', '--without-frontend']
      )
      expect(described_class.with_flags(['--start-scripts=go2'])).to include('--start-scripts=go2,ubersuite_webui_frontend')
    end

    it 'is idempotent and leaves its argument unchanged' do
      argv = ['--gui'].freeze
      once = described_class.with_flags(argv)

      expect(described_class.with_flags(once)).to eq(once)
      expect(argv).to eq(['--gui'])
    end

    it 'yields arguments Lich resolves as a headless Saga session' do
      argv = described_class.with_flags([])
      helpers = Lich::Common::Authentication::LoginHelpers

      expect(helpers.resolve_lookup_frontend('saga', argv)).to eq(:__unset)
      expect(helpers.resolve_headless_frontend(argv)).to eq('saga')
    end
  end

  describe '.start_scripts' do
    it 'accepts a comma-separated string, a list or nothing' do
      expect(described_class.start_scripts).to eq(['ubersuite_webui_frontend'])
      expect(described_class.start_scripts('a, b')).to eq(%w[a b ubersuite_webui_frontend])
      expect(described_class.start_scripts(%w[a ubersuite_webui_frontend])).to eq(%w[a ubersuite_webui_frontend])
    end
  end

  describe '.preflight' do
    let(:installed) { ->(name) { name == 'ubersuite_webui_frontend' } }

    it 'is ready when the script is installed and WebUI windows may open' do
      expect(described_class.preflight(script_exists: installed, presentation_enabled: -> { true })).to be_nil
    end

    it 'refuses when WebUI presentation is disabled, before looking for the script' do
      lookup = ->(_name) { raise 'script lookup should not run' }

      reason = described_class.preflight(script_exists: lookup, presentation_enabled: -> { false })

      expect(reason).to include('Play in UberSuite (Lich Webui Frontend)', '--no-gui')
    end

    it 'refuses when the frontend script is not installed' do
      reason = described_class.preflight(script_exists: ->(_name) { false }, presentation_enabled: -> { true })

      expect(reason).to include('ubersuite_webui_frontend script is not installed')
    end

    it 'reports a failed check as unavailable without raising' do
      reason = described_class.preflight(script_exists: ->(_name) { raise IOError, 'synthetic' },
                                         presentation_enabled: -> { true })

      expect(reason).to include('could not check')
    end

    it 'reads the process presentation policy and the script resolver by default' do
      allow(Lich::WebUI).to receive(:presentation_enabled?).and_return(true) if defined?(Lich::WebUI)
      stub_const('Lich::WebUI', Module.new { def self.presentation_enabled? = true }) unless defined?(Lich::WebUI)
      script = class_double('Lich::Common::Script', exists?: false)
      stub_const('Lich::Common::Script', script)

      expect(described_class.preflight).to include('not installed')
      expect(script).to have_received(:exists?).with('ubersuite_webui_frontend')
    end
  end
end
