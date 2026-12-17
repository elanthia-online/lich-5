require_relative '../../login_spec_helper'
require_relative '../../../lib/common/session_launcher'
require_relative '../../../lib/gemcheck'

# Contract-first spec for persistent launcher child-process spawning.
# Validates CLI-style argv handoff and detached process behavior.
RSpec.describe Lich::Common::SessionLauncher do
  let(:launch_data) do
    [
      'KEY=test',
      'GAME=STORM',
      'GAMECODE=GST',
      'CUSTOMLAUNCH=/path/to/custom'
    ]
  end

  before(:each) do
    allow(RbConfig).to receive(:ruby).and_return('/usr/bin/ruby')
    # Keep legacy spawn assertions stable unless explicitly testing optional passthrough.
    allow(described_class).to receive(:optional_spawn_flags).and_return([])
    allow(Process).to receive(:detach)
    allow(described_class).to receive(:spawn).and_return(1234)
  end

  describe 'with --bypass-gemcheck on this launcher' do
    let(:context) { { char_name: 'Tsetem', game_code: 'GST', frontend: 'avalon' } }

    def child_args
      described_class.send(:build_spawn_args, '/lich/lich.rbw', {}, context)
    end

    it 'starts each session with the flag too, after its other arguments' do
      stub_const('ARGV', ['--Bypass-GemCheck', '--gui'])
      expect(child_args).to eq(['/lich/lich.rbw', '--login', 'Tsetem', '--GST', '--avalon', '--bypass-gemcheck'])
    end

    it 'adds nothing without the flag, even when the variable is set (the child inherits it)' do
      stub_const('ARGV', ['--gui'])
      stub_const('ENV', { 'LICH_BYPASS_GEMCHECK' => '1' })
      expect(child_args).not_to include('--bypass-gemcheck')
    end

    it 'leaves the session to resolve its instance from its own game flag' do
      stub_const('ARGV', ['--bypass-gemcheck'])
      expect(Lich::Common::Authentication::LoginHelpers.resolve_instance(child_args.drop(1))).to eq('GST')
    end
  end

  describe 'headless and startup-script context' do
    def child_args(context)
      stub_const('ARGV', [])
      described_class.send(:build_spawn_args, '/lich/lich.rbw', {}, { char_name: 'Tsetem', game_code: 'GST' }.merge(context))
    end

    it 'starts the child without a frontend and with its startup scripts after the launch flags' do
      args = child_args(frontend: 'saga', custom_launch: nil, without_frontend: true,
                        start_scripts: ['go2', ' ubersuite_webui_frontend ', ''])

      expect(args).to eq(['/lich/lich.rbw', '--login', 'Tsetem', '--GST', '--saga',
                          '--without-frontend', '--start-scripts=go2,ubersuite_webui_frontend'])
    end

    it 'adds neither flag unless the context asks for it' do
      args = child_args(frontend: 'stormfront', without_frontend: 'yes', start_scripts: [])

      expect(args).to eq(['/lich/lich.rbw', '--login', 'Tsetem', '--GST', '--stormfront'])
    end

    it 'marks a launcher-started UberSuite session for frontend supervision' do
      args = child_args(frontend: 'saga', without_frontend: true, start_scripts: ['ubersuite_webui_frontend'], ubersuite: true)

      expect(Lich::Common::UberSuitePlay.managed_session?(args)).to be true
    end

    it 'drops the launch-data custom command when the context names none' do
      args = described_class.send(:build_spawn_args, '/lich/lich.rbw', { 'CUSTOMLAUNCH' => '/path/to/custom' },
                                  { char_name: 'Tsetem', game_code: 'GST', frontend: 'saga', custom_launch: nil,
                                    without_frontend: true })

      expect(args).not_to include(a_string_starting_with('--custom-launch'))
      expect(Lich::Common::Authentication::LoginHelpers.resolve_lookup_frontend('saga', args)).to eq(:__unset)
    end
  end

  it 'defines a SessionLauncher constant' do
    expect(defined?(Lich::Common::SessionLauncher)).to eq('constant')
  end

  it 'launches a detached child session with CLI args from launch_context' do
    result = described_class.launch(
      launch_data,
      launch_context: {
        char_name: 'Tsetem',
        game_code: 'GST',
        frontend: 'avalon',
        custom_launch: '/path/to/custom'
      }
    )

    expect(result).to eq({ ok: true, pid: 1234 })
    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--avalon',
      '--custom-launch=/path/to/custom',
      hash_including(chdir: anything)
    )
    expect(Process).to have_received(:detach).with(1234)
  end

  it 'falls back to launch_data values when launch_context is not provided' do
    launch_data_with_name = launch_data + ['CHARACTER=Tsetem']

    result = described_class.launch(launch_data_with_name)

    expect(result).to eq({ ok: true, pid: 1234 })
    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      hash_including(chdir: anything)
    )
  end

  it 'maps Saga launch data back to the Saga CLI selector' do
    saga_launch_data = launch_data.reject { |line| line.start_with?('GAME=') }
    saga_launch_data.concat(['CHARACTER=Tsetem', 'GAME=SAGA'])

    described_class.launch(saga_launch_data)

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--saga',
      '--custom-launch=/path/to/custom',
      hash_including(chdir: anything)
    )
  end

  it 'returns structured error when character is missing' do
    result = described_class.launch(launch_data)
    expect(result[:ok]).to be false
    expect(result[:error]).to include('missing character')
  end

  it 'prefers the stable frontend identity carried in launch data over legacy GAME mapping' do
    described_class.launch(launch_data + ['CHARACTER=Tsetem', 'FRONTEND=vellum'])

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--frontend=vellum',
      '--custom-launch=/path/to/custom',
      hash_including(chdir: anything)
    )
  end

  it 'does not reuse a registry-derived custom command as a saved-entry filter' do
    described_class.launch(
      launch_data + ['CHARACTER=Tsetem', 'FRONTEND=vellum'],
      launch_context: { frontend: 'vellum', custom_launch: nil }
    )

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--frontend=vellum',
      hash_including(chdir: anything)
    )
  end

  it 'falls back to legacy GAME mapping when stable frontend identity is blank' do
    described_class.launch(launch_data + ['CHARACTER=Tsetem', 'FRONTEND='])

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      hash_including(chdir: anything)
    )
  end

  it 'returns structured error details when launch_data is invalid' do
    result = described_class.launch([])
    expect(result).to eq({ ok: false, error: 'launch_data must be a non-empty Array' })
  end

  it 'uses rubyw on Windows' do
    allow(Lich::Common::Frontend).to receive(:platform_key).and_return(:windows)
    allow(RbConfig).to receive(:ruby).and_return('C:/Ruby/bin/ruby.exe')
    allow(File).to receive(:file?).with('C:/Ruby/bin/rubyw.exe').and_return(true)

    expect(described_class.send(:ruby_binary)).to eq('C:/Ruby/bin/rubyw.exe')
  end

  it 'delegates Ruby selection to the shared resolver' do
    allow(Lich::Common::RubyExecutable).to receive(:resolve).and_return('/opt/ruby/bin/ruby')

    expect(described_class.send(:ruby_binary)).to eq('/opt/ruby/bin/ruby')
    expect(Lich::Common::RubyExecutable).to have_received(:resolve)
  end

  it 'forwards optional dark mode and directory flags only when defined' do
    allow(described_class).to receive(:optional_spawn_flags).and_call_original
    allow(Lich).to receive(:track_dark_mode).and_return(true)
    stub_const('LICH_DIR', '/tmp/lich-home')

    result = described_class.launch(
      launch_data + ['CHARACTER=Tsetem'],
      launch_context: {
        frontend: 'stormfront'
      }
    )

    expect(result).to eq({ ok: true, pid: 1234 })
    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      '--dark-mode=true',
      hash_including(chdir: '/tmp/lich-home')
    )
  end

  it 'forwards explicit non-default directory overrides' do
    allow(described_class).to receive(:optional_spawn_flags).and_call_original
    allow(Lich).to receive(:track_dark_mode).and_return(nil)
    stub_const('LICH_DIR', '/tmp/lich-home')
    stub_const('DATA_DIR', '/tmp/lich-home/data')
    stub_const('SCRIPT_DIR', '/tmp/lich-home/scripts')

    described_class.launch(
      launch_data + ['CHARACTER=Tsetem'],
      launch_context: {
        frontend: 'stormfront',
        data_dir: '/tmp/alt-data',
        script_dir: '/tmp/lich-home/scripts'
      }
    )

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      '--data=/tmp/alt-data',
      hash_including(chdir: '/tmp/lich-home')
    )
  end

  it 'forces the parent data directory into detached Multi-Launch children' do
    allow(described_class).to receive(:optional_spawn_flags).and_call_original
    allow(Lich).to receive(:track_dark_mode).and_return(nil)
    stub_const('DATA_DIR', '/tmp/active-data')

    described_class.launch(
      launch_data + ['CHARACTER=Tsetem'],
      launch_context: { frontend: 'stormfront', data_dir: '/tmp/active-data', force_path_flags: true }
    )

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby', File.expand_path($PROGRAM_NAME), '--login', 'Tsetem', '--GST', '--stormfront',
      '--custom-launch=/path/to/custom', '--data=/tmp/active-data', hash_including(chdir: anything)
    )
  end

  it 'still suppresses a default-valued data directory when path flags are not forced' do
    allow(described_class).to receive(:optional_spawn_flags).and_call_original
    allow(Lich).to receive(:track_dark_mode).and_return(nil)
    stub_const('DATA_DIR', '/tmp/active-data')

    described_class.launch(
      launch_data + ['CHARACTER=Tsetem'],
      launch_context: { frontend: 'stormfront', data_dir: '/tmp/active-data' }
    )

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby', File.expand_path($PROGRAM_NAME), '--login', 'Tsetem', '--GST', '--stormfront',
      '--custom-launch=/path/to/custom', hash_including(chdir: anything)
    )
  end

  it 'keeps an explicitly empty data directory as an opt-out when path flags are forced' do
    allow(described_class).to receive(:optional_spawn_flags).and_call_original
    allow(Lich).to receive(:track_dark_mode).and_return(nil)
    stub_const('DATA_DIR', '/tmp/active-data')

    described_class.launch(
      launch_data + ['CHARACTER=Tsetem'],
      launch_context: { frontend: 'stormfront', data_dir: '', force_path_flags: true }
    )

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby', File.expand_path($PROGRAM_NAME), '--login', 'Tsetem', '--GST', '--stormfront',
      '--custom-launch=/path/to/custom', hash_including(chdir: anything)
    )
  end

  it 'forwards an explicit active_session_dir override' do
    allow(described_class).to receive(:optional_spawn_flags).and_call_original
    allow(Lich).to receive(:track_dark_mode).and_return(nil)
    stub_const('LICH_DIR', '/tmp/lich-home')

    described_class.launch(
      launch_data + ['CHARACTER=Tsetem'],
      launch_context: {
        frontend: 'stormfront',
        active_session_dir: '/tmp/shared-active-sessions'
      }
    )

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      '--active-session-dir=/tmp/shared-active-sessions',
      hash_including(chdir: '/tmp/lich-home')
    )
  end

  it 'still forwards active_session_dir even when it matches this process own constant' do
    # active-session-dir has no constants.rb default the way DATA_DIR/SCRIPT_DIR
    # do, so a spawned child cannot re-derive the parent's ACTIVE_SESSION_DIR on
    # its own -- unlike the other path flags, "matches the current value" must
    # never be treated as "the child would get this anyway" and suppressed.
    allow(described_class).to receive(:optional_spawn_flags).and_call_original
    allow(Lich).to receive(:track_dark_mode).and_return(nil)
    stub_const('LICH_DIR', '/tmp/lich-home')
    stub_const('ACTIVE_SESSION_DIR', '/tmp/shared-active-sessions')

    described_class.launch(
      launch_data + ['CHARACTER=Tsetem'],
      launch_context: {
        frontend: 'stormfront',
        active_session_dir: '/tmp/shared-active-sessions'
      }
    )

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      '--active-session-dir=/tmp/shared-active-sessions',
      hash_including(chdir: '/tmp/lich-home')
    )
  end

  it 'inherits this process active_session_dir when the launch context omits it' do
    # Launch contexts can carry account and frontend keys without directory
    # overrides. Without inheritance the parent's --active-session-dir is
    # dropped on every child, and each one coordinates through its own TEMP_DIR
    # instead of the shared registry.
    allow(described_class).to receive(:optional_spawn_flags).and_call_original
    allow(Lich).to receive(:track_dark_mode).and_return(nil)
    stub_const('LICH_DIR', '/tmp/lich-home')
    stub_const('ACTIVE_SESSION_DIR', '/tmp/shared-active-sessions')

    described_class.launch(
      launch_data + ['CHARACTER=Tsetem'],
      launch_context: {
        frontend: 'stormfront',
        user_id: 'someaccount',
        saved_entry: true
      }
    )

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      '--active-session-dir=/tmp/shared-active-sessions',
      hash_including(chdir: '/tmp/lich-home')
    )
  end

  it 'inherits this process active_session_dir when no launch_context is given at all' do
    allow(described_class).to receive(:optional_spawn_flags).and_call_original
    allow(Lich).to receive(:track_dark_mode).and_return(nil)
    stub_const('LICH_DIR', '/tmp/lich-home')
    stub_const('ACTIVE_SESSION_DIR', '/tmp/shared-active-sessions')

    described_class.launch(launch_data + ['CHARACTER=Tsetem'])

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      '--active-session-dir=/tmp/shared-active-sessions',
      hash_including(chdir: '/tmp/lich-home')
    )
  end

  it 'treats an explicitly empty active_session_dir as an opt-out rather than inheriting' do
    allow(described_class).to receive(:optional_spawn_flags).and_call_original
    allow(Lich).to receive(:track_dark_mode).and_return(nil)
    stub_const('LICH_DIR', '/tmp/lich-home')
    stub_const('ACTIVE_SESSION_DIR', '/tmp/shared-active-sessions')

    described_class.launch(
      launch_data + ['CHARACTER=Tsetem'],
      launch_context: {
        frontend: 'stormfront',
        active_session_dir: nil
      }
    )

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      hash_including(chdir: '/tmp/lich-home')
    )
  end

  it 'emits no active-session-dir flag when this process has none' do
    allow(described_class).to receive(:optional_spawn_flags).and_call_original
    allow(Lich).to receive(:track_dark_mode).and_return(nil)
    stub_const('LICH_DIR', '/tmp/lich-home')
    hide_const('ACTIVE_SESSION_DIR') if Object.const_defined?(:ACTIVE_SESSION_DIR)

    described_class.launch(
      launch_data + ['CHARACTER=Tsetem'],
      launch_context: { frontend: 'stormfront' }
    )

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      hash_including(chdir: '/tmp/lich-home')
    )
  end

  it 'uses per-launch home_dir for chdir when provided in launch_context' do
    launch_data_with_name = launch_data + ['CHARACTER=Tsetem']

    described_class.launch(
      launch_data_with_name,
      launch_context: {
        home_dir: '/tmp/override-home'
      }
    )

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--GST',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      hash_including(chdir: '/tmp/override-home')
    )
  end

  it 'hands the child an instance flag that resolves back to the requested game code' do
    login_helpers = Lich::Common::Authentication::LoginHelpers
    spawned = []
    allow(described_class).to receive(:spawn) do |*args|
      spawned << args
      1234
    end

    login_helpers::VALID_GAME_CODES.each do |code|
      described_class.launch(launch_data, launch_context: { char_name: 'Tsetem', game_code: code.downcase })
    end

    expect(spawned.size).to eq(login_helpers::VALID_GAME_CODES.size)
    login_helpers::VALID_GAME_CODES.zip(spawned).each do |code, args|
      child_argv = args[2..].grep(String)
      expect(child_argv[0, 3]).to eq(['--login', 'Tsetem', "--#{code}"])
      expect(login_helpers.resolve_login_args(child_argv).first).to eq(code)
    end
  end

  it 'omits the instance flag when neither launch_context nor launch_data names a game code' do
    no_code_launch_data = launch_data.reject { |line| line.start_with?('GAMECODE=') }

    described_class.launch(no_code_launch_data, launch_context: { char_name: 'Tsetem' })

    expect(described_class).to have_received(:spawn).with(
      '/usr/bin/ruby',
      File.expand_path($PROGRAM_NAME),
      '--login', 'Tsetem',
      '--stormfront',
      '--custom-launch=/path/to/custom',
      hash_including(chdir: anything)
    )
  end
end
