# frozen_string_literal: true

require_relative '../../spec_helper'
require 'common/ubersuite_play'
require 'common/authentication/login_helpers'
require 'main/user_exit_dispatch'

RSpec.describe Lich::Common::UberSuitePlay do
  describe '.with_flags' do
    it 'adds the headless, Saga identity and startup-script flags' do
      expect(described_class.with_flags(['--gui'])).to eq(
        ['--gui', '--without-frontend', '--saga', '--ubersuite-launch', '--start-scripts=ubersuite_webui_frontend']
      )
    end

    it 'keeps existing startup scripts in order and appends the frontend script once' do
      argv = ['--start-scripts=go2, repository,,ubersuite_webui_frontend', '--saga']

      expect(described_class.with_flags(argv)).to eq(
        ['--start-scripts=go2,repository,ubersuite_webui_frontend', '--saga', '--without-frontend', '--ubersuite-launch']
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
      script = class_double('Lich::Common::Script', startable_as?: false)
      stub_const('Lich::Common::Script', script)

      expect(described_class.preflight).to include('not installed')
      expect(script).to have_received(:startable_as?).with('ubersuite_webui_frontend')
    end
  end

  describe '.managed_session?' do
    it 'supervises only launcher-marked sessions with no other client' do
      args = described_class.with_flags([])

      expect(described_class.managed_session?(args)).to be true
      expect(described_class.managed_session?(args - ['--ubersuite-launch'])).to be false
      expect(described_class.managed_session?(args - ['--without-frontend'])).to be false
      expect(described_class.managed_session?(args + ['--detachable-client=0'])).to be false
      expect(described_class.managed_session?(args + ['--pipe'])).to be false
    end
  end

  describe '.supervise' do
    let(:script_class) { class_double('Lich::Common::Script') }
    let(:coordinator) { Lich::Common::ShutdownCoordinator }
    let(:dispatch) { Lich::Main::UserExitDispatch }

    before do
      stub_const('Lich::Common::Script', script_class)
      allow(script_class).to receive(:startable_as?).with(described_class::SCRIPT).and_return(true)
      allow(script_class).to receive(:running).and_return([])
      allow(script_class).to receive(:hidden).and_return([])
      allow(Lich).to receive(:log)
      allow(coordinator).to receive(:requested?).and_return(false)
      allow(dispatch).to receive(:run_orderly_user_shutdown)
    end

    it 'requests orderly logout when the frontend cannot be started' do
      allow(script_class).to receive(:start).with(described_class::SCRIPT).and_return(nil)

      described_class.supervise.value

      expect(dispatch).to have_received(:run_orderly_user_shutdown)
        .with(source: :ubersuite_launcher, server_exit_command: "#{$cmd_prefix}quit").once
    end

    it 'logs a load error and requests orderly logout' do
      allow(script_class).to receive(:start).and_raise(LoadError, 'fixture missing')

      described_class.supervise.value

      expect(Lich).to have_received(:log).with('error: UberSuite frontend failed (LoadError)')
      expect(dispatch).to have_received(:run_orderly_user_shutdown).once
    end

    it 'does not fall back to starting a different script if the frontend file disappears' do
      allow(script_class).to receive(:startable_as?).with(described_class::SCRIPT).and_return(false)
      expect(script_class).not_to receive(:start)

      described_class.supervise.value

      expect(dispatch).to have_received(:run_orderly_user_shutdown).once
    end

    it 'joins the exact frontend already started by autostart' do
      script = instance_double('Lich::Common::Script', name: described_class::SCRIPT, join: nil)
      allow(script_class).to receive(:start).with(described_class::SCRIPT).and_return(nil)
      allow(script_class).to receive(:hidden).and_return([script])

      described_class.supervise.value

      expect(script).to have_received(:join).ordered
      expect(dispatch).to have_received(:run_orderly_user_shutdown).ordered
    end

    it 'waits for the running frontend before recovering from an unexpected exit' do
      script = instance_double('Lich::Common::Script', join: nil)
      allow(script_class).to receive(:start).and_return(script)

      described_class.supervise.value

      expect(script).to have_received(:join).ordered
      expect(dispatch).to have_received(:run_orderly_user_shutdown).ordered
    end

    it 'leaves a shutdown that the frontend already requested alone' do
      script = instance_double('Lich::Common::Script', join: nil)
      allow(script_class).to receive(:start).and_return(script)
      allow(coordinator).to receive(:requested?).and_return(true)

      described_class.supervise.value

      expect(dispatch).not_to have_received(:run_orderly_user_shutdown)
    end
  end
end
