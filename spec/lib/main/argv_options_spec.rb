# frozen_string_literal: true

require 'rspec'
require 'tmpdir'
require 'socket'
require 'fiddle'
require_relative '../../../lib/common/windows_native'

# lib/main/argv_options.rb pulls a heavy require chain and auto-executes
# ArgvOptions.process_argv at load time, so it cannot be required in isolation.
# To exercise SideEffects.handle_hosts_dir without booting the whole ARGV
# pipeline, lift the real method body out of the source file and eval it into a
# lightweight harness. Extracting from source (rather than duplicating the
# logic here) keeps this spec bound to the shipping code and guards drift.
RSpec.describe 'Lich::Main::ArgvOptions::SideEffects.handle_hosts_dir' do
  source_path = File.expand_path('../../../lib/main/argv_options.rb', __dir__)

  harness_class = Class.new do
    source = File.read(source_path)
    method_body = source[/^(?<ind>[ \t]*)def self\.handle_hosts_dir\(argv_options\).*?^\k<ind>end$/m]
    raise 'could not extract handle_hosts_dir from argv_options.rb' unless method_body

    # Rebind as an instance method on the harness (drop the `self.`).
    module_eval(method_body.sub('def self.handle_hosts_dir', 'def handle_hosts_dir'))
  end

  let(:harness) { harness_class.new }
  let(:argv_options) { {} }

  around do |example|
    original_argv = ARGV.dup
    begin
      example.run
    ensure
      ARGV.replace(original_argv)
    end
  end

  def set_argv(*args)
    ARGV.replace(args)
  end

  it 'parses the equals form and records a normalized directory' do
    Dir.mktmpdir do |dir|
      set_argv("--hosts-dir=#{dir}")

      harness.handle_hosts_dir(argv_options)

      expect(argv_options[:hosts_dir]).to eq("#{dir}/")
      expect(ARGV).not_to include("--hosts-dir=#{dir}")
    end
  end

  it 'does not append a second trailing slash when one is already present' do
    Dir.mktmpdir do |dir|
      set_argv("--hosts-dir=#{dir}/")

      harness.handle_hosts_dir(argv_options)

      expect(argv_options[:hosts_dir]).to eq("#{dir}/")
    end
  end

  it 'records a directory that does not exist, so it never falls back to the system hosts file' do
    missing = File.join(Dir.tmpdir, "lich-missing-hosts-#{Process.pid}")
    set_argv("--hosts-dir=#{missing}")

    # The warning comes from handle_hosts_file, which resolves DIR/hosts.
    expect { harness.handle_hosts_dir(argv_options) }.not_to output.to_stdout

    expect(argv_options[:hosts_dir]).to eq("#{missing}/")
    expect(ARGV).not_to include("--hosts-dir=#{missing}")
  end

  it 'normalises backslashes' do
    set_argv('--hosts-dir=C:\\Lich\\hosts-dir')

    harness.handle_hosts_dir(argv_options)

    expect(argv_options[:hosts_dir]).to eq('C:/Lich/hosts-dir/')
  end

  it 'ignores the legacy space-separated form (regression guard for the equals switch)' do
    Dir.mktmpdir do |dir|
      set_argv('--hosts-dir', dir)

      harness.handle_hosts_dir(argv_options)

      expect(argv_options).not_to have_key(:hosts_dir)
      # Neither token matches the equals form, so ARGV is left untouched.
      expect(ARGV).to eq(['--hosts-dir', dir])
    end
  end
end

RSpec.describe 'Lich::Main::ArgvOptions::SideEffects.handle_hosts_file' do
  source_path = File.expand_path('../../../lib/main/argv_options.rb', __dir__)

  harness_class = Class.new do
    source = File.read(source_path)
    method_body = source[/^(?<ind>[ \t]*)def self\.handle_hosts_file\(argv_options\).*?^\k<ind>end$/m]
    raise 'could not extract handle_hosts_file from argv_options.rb' unless method_body

    module_eval(method_body.sub('def self.handle_hosts_file', 'def handle_hosts_file'))

    attr_reader :announced

    def announce(level, message)
      (@announced ||= []) << [level, message]
    end
  end

  let(:harness) { harness_class.new }
  let(:lich) { Module.new { singleton_class.send(:attr_accessor, :hosts_file) } }

  before { stub_const('Lich', lich) }

  it 'makes --hosts-file the hosts file Lich edits' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'hosts')
      File.write(path, '')

      harness.handle_hosts_file({ hosts_file: path })

      expect(lich.hosts_file).to eq(path)
      expect(harness.announced).to be_nil
    end
  end

  it 'uses DIR/hosts for --hosts-dir' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'hosts'), '')

      harness.handle_hosts_file({ hosts_dir: "#{dir}/" })

      expect(lich.hosts_file).to eq("#{dir}/hosts")
    end
  end

  it 'prefers --hosts-file over --hosts-dir' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'mine')
      File.write(path, '')

      harness.handle_hosts_file({ hosts_file: path, hosts_dir: "#{dir}/" })

      expect(lich.hosts_file).to eq(path)
    end
  end

  it 'keeps a path in a directory that does not exist, and warns that nothing will be redirected' do
    missing_dir = File.join(Dir.tmpdir, "lich-no-hosts-#{Process.pid}")
    missing = File.join(missing_dir, 'hosts')

    harness.handle_hosts_file({ hosts_file: missing })

    expect(lich.hosts_file).to eq(missing)
    expect(harness.announced).to eq([['warning', "hosts directory #{missing_dir} does not exist; Lich will not redirect the game host through a hosts file"]])
  end

  it 'keeps a missing file in an existing directory, and names the file' do
    Dir.mktmpdir do |dir|
      missing = File.join(dir, 'hosts')

      harness.handle_hosts_file({ hosts_file: missing })

      expect(lich.hosts_file).to eq(missing)
      expect(harness.announced).to eq([['warning', "hosts file #{missing} does not exist; Lich will not redirect the game host through a hosts file"]])
    end
  end

  it 'leaves the system lookup alone without either option' do
    harness.handle_hosts_file({})

    expect(lich.hosts_file).to be_nil
  end

  it 'is wired into SideEffects after --hosts-dir, and --hosts-file is parsed into the option it reads' do
    source = File.read(source_path)
    expect(source).to match(/handle_hosts_dir\(argv_options\)\r?\n[ \t]*handle_hosts_file\(argv_options\)/)
    expect(source).to match(/when \/\^--hosts-file=\(\.\+\)\$\/i\r?\n[ \t]*@argv_options\[:hosts_file\] = \$1/)
  end
end

RSpec.describe 'Lich::Main::ArgvOptions::SideEffects --hosts-dir through to the hosts file' do
  # Both handlers in the order SideEffects.execute runs them, so what
  # handle_hosts_dir records is what handle_hosts_file reads.
  source_path = File.expand_path('../../../lib/main/argv_options.rb', __dir__)

  harness_class = Class.new do
    source = File.read(source_path)
    %w[handle_hosts_dir handle_hosts_file].each do |name|
      body = source[/^(?<ind>[ \t]*)def self\.#{name}\(argv_options\).*?^\k<ind>end$/m]
      raise "could not extract #{name} from argv_options.rb" unless body

      module_eval(body.sub("def self.#{name}", "def #{name}"))
    end

    attr_reader :announced

    def announce(level, message)
      (@announced ||= []) << [level, message]
    end

    def run(argv_options)
      handle_hosts_dir(argv_options)
      handle_hosts_file(argv_options)
    end
  end

  let(:harness) { harness_class.new }
  let(:lich) { Module.new { singleton_class.send(:attr_accessor, :hosts_file) } }

  before { stub_const('Lich', lich) }

  around do |example|
    original_argv = ARGV.dup
    begin
      example.run
    ensure
      ARGV.replace(original_argv)
    end
  end

  it 'points Lich at DIR/hosts in an existing directory' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'hosts'), '')
      ARGV.replace(["--hosts-dir=#{dir}"])

      harness.run({})

      expect(lich.hosts_file).to eq("#{dir}/hosts")
      expect(harness.announced).to be_nil
    end
  end

  it 'never falls back to the system hosts file for a directory that does not exist' do
    missing = File.join(Dir.tmpdir, "lich-missing-hosts-dir-#{Process.pid}")
    ARGV.replace(["--hosts-dir=#{missing}"])

    harness.run({})

    expect(lich.hosts_file).to eq("#{missing}/hosts")
    expect(harness.announced.size).to eq(1)
    expect(harness.announced.first.last).to include(missing, 'does not exist', 'will not redirect')
  end

  it 'names the full path when --hosts-dir is a file, not a directory' do
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'hosts')
      File.write(file, '')
      ARGV.replace(["--hosts-dir=#{file}"])

      harness.run({})

      expect(lich.hosts_file).to eq("#{file}/hosts")
      expect(harness.announced).to eq([['warning', "hosts file #{file}/hosts does not exist; Lich will not redirect the game host through a hosts file"]])
    end
  end
end

RSpec.describe 'Lich::Main::ArgvOptions::SideEffects.handle_sentinel' do
  source_path = File.expand_path('../../../lib/main/argv_options.rb', __dir__)

  harness_class = Class.new do
    source = File.read(source_path)
    method_body = source[/^(?<ind>[ \t]*)def self\.handle_sentinel\(argv_options\).*?^\k<ind>end$/m]
    raise 'could not extract handle_sentinel from argv_options.rb' unless method_body

    module_eval(method_body.sub('def self.handle_sentinel', 'def handle_sentinel'))
  end

  let(:harness) { harness_class.new }
  let(:frontend) { Module.new { singleton_class.send(:attr_accessor, :sentinel_requested) } }

  before { stub_const('Lich::Common::Frontend', frontend) }

  it 'requests the origin sentinel when --sentinel was parsed' do
    harness.handle_sentinel({ sentinel: true })

    expect(frontend.sentinel_requested).to be true
  end

  it 'leaves the sentinel alone without the flag' do
    harness.handle_sentinel({})

    expect(frontend.sentinel_requested).to be_nil
  end

  it 'parses --sentinel into the option the side effect reads' do
    expect(File.read(source_path)).to match(/^[ \t]*when \/\^--sentinel\$\/i\r?\n[ \t]*@argv_options\[:sentinel\] = true/)
  end
end

require_relative '../../../lib/common/client_capabilities'

# announce logs as well as printing; run alone, this file has no Lich.log.
module Lich
  def self.log(_msg); end
end unless Lich.respond_to?(:log)

RSpec.describe 'Lich::Main::ArgvOptions --frontend-caps' do
  source_path = File.expand_path('../../../lib/main/argv_options.rb', __dir__)
  source = File.read(source_path)

  harness_class = Class.new do
    %w[handle_frontend_caps announce].each do |name|
      method_body = source[/^(?<ind>[ \t]*)def self\.#{name}\(.*?^\k<ind>end$/m]
      raise "could not extract #{name} from argv_options.rb" unless method_body

      module_eval(method_body.sub("def self.#{name}", "def #{name}"))
    end
  end

  parser = Module.new do
    body = source[/^(?<ind>[ \t]*)module OptionParser\n(?<body>.*?)^\k<ind>end$/m, :body]
    raise 'could not extract OptionParser from argv_options.rb' unless body

    module_eval(body)
  end

  let(:harness) { harness_class.new }
  let(:capabilities) { Lich::Common::ClientCapabilities }

  around do |example|
    saved = [ARGV.dup, capabilities.launch_capabilities, $frontend, capabilities.launch_feeds]
    begin
      example.run
    ensure
      ARGV.replace(saved[0])
      capabilities.launch_capabilities = saved[1]
      $frontend = saved[2]
      capabilities.launch_feeds = saved[3]
    end
  end

  before { allow(Lich).to receive(:log) }

  it 'parses the flag into the option the side effect reads' do
    ARGV.replace(['--frontend-caps=game_links,double_bold'])
    expect(parser.execute[:frontend_caps]).to eq('game_links,double_bold')
  end

  it 'parses an empty list too' do
    ARGV.replace(['--frontend-caps='])
    expect(parser.execute[:frontend_caps]).to eq('')
  end

  it 'sets the launch set every undeclared client gets' do
    harness.handle_frontend_caps({ frontend_caps: 'double_bold,room_element' })
    expect(capabilities.launch_capabilities).to eq(%i[room_element double_bold])
  end

  it 'sets the empty set for an empty list' do
    harness.handle_frontend_caps({ frontend_caps: '' })
    expect(capabilities.launch_capabilities).to eq([])
  end

  it 'warns about names it does not know and keeps the rest' do
    expect { harness.handle_frontend_caps({ frontend_caps: 'game_links,sparkles' }) }
      .to output(/warning: --frontend-caps: ignoring unknown capabilities: sparkles/).to_stdout
    expect(capabilities.launch_capabilities).to eq([:game_links])
  end

  # script_list is a feed, not a rewrite: naming it alone must not replace
  # the catalog rewrites (a Saga session would lose its rich stream).
  it 'adds a feed without touching the rewrites or warning' do
    capabilities.launch_capabilities = nil
    expect { harness.handle_frontend_caps({ frontend_caps: 'script_list' }) }.not_to output.to_stdout
    expect(capabilities.launch_capabilities).to be_nil
    expect(capabilities.launch_feeds).to eq([:script_list])
  end

  it 'leaves the catalog default in place without the flag' do
    capabilities.launch_capabilities = nil
    harness.handle_frontend_caps({})
    expect(capabilities.launch_capabilities).to be_nil
  end
end

RSpec.describe 'Lich::Main::ArgvOptions::SideEffects.port_in_use?' do
  source_path = File.expand_path('../../../lib/main/argv_options.rb', __dir__)

  harness_class = Class.new do
    method_body = File.read(source_path)[/^(?<ind>[ \t]*)def self\.port_in_use\?\(host, port\).*?^\k<ind>end$/m]
    raise 'could not extract port_in_use? from argv_options.rb' unless method_body

    module_eval(method_body.sub('def self.port_in_use?', 'def port_in_use?'))
  end

  let(:harness) { harness_class.new }

  it 'reports a port held by a live listener as in use, and a freed one as free' do
    server = TCPServer.new('127.0.0.1', 0)
    port = server.addr[1]
    expect(harness.port_in_use?('127.0.0.1', port)).to be true
    server.close
    expect(harness.port_in_use?('127.0.0.1', port)).to be false
  end
end

RSpec.describe 'Lich::Main::ArgvOptions::SideEffects.handle_sal_launch' do
  source_path = File.expand_path('../../../lib/main/argv_options.rb', __dir__)

  # Constants in the extracted bodies resolve against this class first, so the
  # recording Lich below shadows the real one without touching global state.
  harness_class = Class.new do
    const_set(:Lich, Module.new do
      # handle_sal_launch reaches Lich::Common::WindowsNative on Windows.
      const_set(:Common, ::Lich::Common)

      class << self
        attr_accessor :dialogs, :logs, :launcher, :windows

        def log(message)
          logs&.push(message)
        end

        def msgbox(args)
          dialogs << args
        end

        # The registered launcher command, fresh each call as the registry
        # read returns it (handle_sal_launch edits it in place).
        def get_simu_launcher
          launcher&.dup
        end

        def windows?
          windows
        end
      end
    end)

    source = File.read(source_path)
    %w[port_in_use\?\(host,\ port\) handle_sal_launch\(argv_options\)].each do |sig|
      body = source[/^(?<ind>[ \t]*)def self\.#{sig}.*?^\k<ind>end$/m]
      raise "could not extract #{sig} from argv_options.rb" unless body

      module_eval(body.sub('def self.', 'def '))
    end
  end

  let(:harness) { harness_class.new }
  let(:dialogs) { harness_class::Lich.dialogs = [] }
  let(:missing_sal) { File.join(Dir.tmpdir, "missing-#{Process.pid}.sal") }

  def launch(options)
    dialogs
    expect { harness.handle_sal_launch({ sal: missing_sal, detachable_client_host: '127.0.0.1' }.merge(options)) }
      .to raise_error(SystemExit)
    dialogs.first
  end

  it 'adds the port hint as an error dialog when the detachable port is held' do
    server = TCPServer.new('127.0.0.1', 0)
    dialog = launch(detachable_client_port: server.addr[1])
    expect(dialog[:icon]).to eq(:error)
    expect(dialog[:message]).to include(missing_sal, "port #{server.addr[1]} is already in use")
  ensure
    server&.close
  end

  it 'omits the hint when no detachable port was given' do
    dialog = launch(detachable_client_port: nil)
    expect(dialog).to eq(message: "error: launch file does not exist: #{missing_sal}", icon: :error)
  end

  context 'with an SGE.sal file for the Simutronics launcher' do
    let(:launcher_cmd) { '"C:\\Program Files (x86)\\Simutronics\\Launcher.exe" /S %1' }
    let(:logs) { harness_class::Lich.logs = [] }
    let(:shell_calls) { [] }

    around do |example|
      Dir.mktmpdir do |dir|
        @sal = File.join(dir, 'SGE.sal')
        File.write(@sal, "GAMECODE=DR\n")
        example.run
      end
    end

    before do
      logs
      harness_class::Lich.launcher = launcher_cmd
      hide_const('Wine')
    end

    after do
      harness_class::Lich.launcher = nil
      harness_class::Lich.windows = nil
    end

    before do
      stub_const('LIB_DIR', File.expand_path('../../../lib', __dir__))
      stub_shell32
    end

    # The shell32 binding behind WindowsNative.shell_execute: records each
    # ShellExecuteW call (text decoded back to UTF-8) and answers with
    # +result+, leaving +last_error+ where Fiddle would.
    def stub_shell32(result: 42, last_error: 1223)
      calls = shell_calls.clear
      shell32 = Module.new
      shell32.define_singleton_method(:ShellExecuteW) do |*args|
        calls << args.map { |arg| arg.is_a?(String) ? arg.encode(Encoding::UTF_8).chomp("\0") : arg }
        result
      end
      allow(Lich::Common::WindowsNative).to receive(:shell32).and_return(shell32)
      allow(Fiddle).to receive(:win32_last_error).and_return(last_error)
    end

    # A ::Win32 like the one requiring win32/registry defines: none of the
    # Lich 4 methods, so a call to any of them fails.
    def stub_win32
      stub_const('Win32', Module.new)
    end

    def hand_off(windows:)
      harness.class::Lich.windows = windows
      expect { harness.handle_sal_launch(sal: @sal) }.to raise_error(SystemExit)
    end

    it 'on Windows, hands the file to the launcher with runas through ShellExecuteW, not Win32' do
      stub_win32

      hand_off(windows: true)

      expect(shell_calls).to eq(
        [[nil, 'runas', 'Launcher.exe', "/S #{@sal}", 'C:\\Program Files (x86)\\Simutronics\\', 1]]
      )
      expect(logs.grep(/^error:/)).to be_empty
    end

    it 'on Windows, logs the ShellExecute failure code and the last error' do
      stub_shell32(result: 2, last_error: 2)

      hand_off(windows: true)

      expect(logs).to include('error: ShellExecute returned 2; last error: 2')
    end

    it 'off Windows, runs the launcher command itself' do
      allow(harness).to receive(:system)

      hand_off(windows: false)

      expect(harness).to have_received(:system).with(launcher_cmd.sub('%1', @sal))
    end

    it 'off Windows, runs the launcher command itself even when ::Win32 is defined' do
      stub_win32
      allow(harness).to receive(:system)

      hand_off(windows: false)

      expect(shell_calls).to be_empty
      expect(harness).to have_received(:system).with(launcher_cmd.sub('%1', @sal))
    end
  end
end

RSpec.describe 'Lich::Main::ArgvOptions::OptionParser.execute and the SGE/SAL link flags' do
  source_path = File.expand_path('../../../lib/main/argv_options.rb', __dir__)
  require_relative '../../../lib/main/legacy_link_flags'

  harness_class = Class.new do
    const_set(:UNLINKS, [])
    unlinks = const_get(:UNLINKS)
    const_set(:LegacyLinkFlags, Module.new { define_singleton_method(:run_unlink_flag) { |flag| unlinks << flag } })
    body = File.read(source_path)[/module OptionParser\n(?<ind>[ \t]*)def self\.execute\n.*?^\k<ind>end$/m]
    raise 'could not extract OptionParser.execute from argv_options.rb' unless body

    module_eval(body.sub(/\Amodule OptionParser\n/, '').sub('def self.execute', 'def execute'))
  end

  let(:calls) { [] }
  let!(:unlinks) { harness_class::UNLINKS.clear }

  around do |example|
    original_argv = ARGV.dup
    begin
      example.run
    ensure
      ARGV.replace(original_argv)
    end
  end

  # A Lich that records any call, so a flag that still reached Lich (a link
  # method, a log line) shows up.
  before do
    record = calls
    lich = Module.new
    lich.define_singleton_method(:method_missing) do |name, *args|
      record << [name, *args]
      true
    end
    lich.define_singleton_method(:respond_to_missing?) { |*| true }
    stub_const('Lich', lich)
  end

  Lich::Main::LegacyLinkFlags::REMOVED_FLAGS.each do |flag|
    it "treats the removed #{flag} as an unknown argument: no exit, no link call" do
      ARGV.replace([flag, '--reconnect'])

      options = nil
      expect { options = harness_class.new.execute }.not_to output.to_stdout

      expect(calls).to be_empty
      expect(unlinks).to be_empty
      expect(options).to eq(reconnect: true)
    end
  end

  Lich::Main::LegacyLinkFlags::UNLINK_FLAGS.each_key do |flag|
    it "runs #{flag} through LegacyLinkFlags, then exits" do
      ARGV.replace([flag, '--reconnect'])

      expect { harness_class.new.execute }.to raise_error(SystemExit)

      expect(unlinks).to eq([flag])
      expect(calls).to be_empty
    end
  end
end

RSpec.describe 'Lich::Main::ArgvOptions::SideEffects.execute and the SGE/SAL link notice' do
  source_path = File.expand_path('../../../lib/main/argv_options.rb', __dir__)

  # The real execute body, with every step it calls recording itself.
  harness_class = Class.new do
    const_set(:EVENTS, [])
    events = const_get(:EVENTS)
    const_set(:LegacyLinkFlags, Module.new { define_singleton_method(:notice_if_linked) { |options| events << [:notice_if_linked, options] } })
    const_set(:StartupTheme, Module.new { define_singleton_method(:apply) { |*| events << :apply } })

    body = File.read(source_path)[/module SideEffects\n(?<ind>[ \t]*)def self\.execute\(argv_options\)\n.*?^\k<ind>end$/m]
    raise 'could not extract SideEffects.execute from argv_options.rb' unless body

    module_eval(body.sub(/\Amodule SideEffects\n/, '').sub('def self.execute', 'def execute'))
    body.scan(/^[ \t]*(handle_\w+)\(argv_options\)/).flatten.each do |name|
      define_method(name) { |*| events << name.to_sym }
    end
  end

  it 'checks for a link with the parsed options, just before the launch file is handled' do
    events = harness_class::EVENTS.clear
    options = { sal: 'C:\\Temp\\Gse.~xt' }

    harness_class.new.execute(options)

    expect(events.last(2)).to eq([[:notice_if_linked, options], :handle_sal_launch])
  end
end

RSpec.describe 'Lich::Main::ArgvOptions.process_argv with an SGE/SAL link flag' do
  source_path = File.expand_path('../../../lib/main/argv_options.rb', __dir__)
  require_relative '../../../lib/main/legacy_link_flags'

  # Constants in the extracted body resolve against this class first: each
  # step of the pipeline records itself, and LegacyLinkFlags is the real one.
  harness_class = Class.new do
    const_set(:EVENTS, [])
    const_set(:LegacyLinkFlags, Lich::Main::LegacyLinkFlags)
    events = const_get(:EVENTS)
    step = lambda do |name, result = nil|
      Module.new { define_singleton_method(name) { |*| (events << name) && result } }
    end
    const_set(:ArgNormalization, step.call(:normalize!))
    const_set(:ArgvOptions, Module.new)
    const_get(:ArgvOptions).const_set(:OptionParser, step.call(:execute, {}))
    const_get(:ArgvOptions).const_set(:SideEffects, Module.new { define_singleton_method(:execute) { |options| options } })
    const_get(:ArgvOptions).const_set(:GameConnection, Module.new { define_singleton_method(:execute) { |options| options } })

    body = File.read(source_path)[/^(?<ind>[ \t]*)def self\.process_argv\n.*?^\k<ind>end$/m]
    raise 'could not extract process_argv from argv_options.rb' unless body

    module_eval(body.sub('def self.process_argv', 'def process_argv'))
  end

  let(:events) { harness_class::EVENTS.clear }

  around do |example|
    original_argv = ARGV.dup
    begin
      example.run
    ensure
      ARGV.replace(original_argv)
    end
  end

  # The Lich that LegacyLinkFlags logs to, and the CLI step process_argv
  # runs first.
  before do
    record = events
    lich = Module.new
    lich.define_singleton_method(:log) { |message| record << [:log, message] }
    cli = Module.new { define_singleton_method(:execute) { record << :cli } }
    lich.const_set(:Common, Module.new.tap { |common| common.const_set(:CLI, Module.new.tap { |m| m.const_set(:CLIOrchestration, cli) }) })
    stub_const('Lich', lich)
  end

  Lich::Main::LegacyLinkFlags::REMOVED_FLAGS.each do |flag|
    it "says #{flag} was removed, then parses as usual" do
      ARGV.replace(['--reconnect', flag])

      harness_class.new.process_argv

      notice = harness_class::LegacyLinkFlags.removal_message(flag)
      expect(events).to eq([:normalize!, :cli, [:log, notice], :execute])
    end
  end

  Lich::Main::LegacyLinkFlags::UNLINK_FLAGS.each_key do |flag|
    it "warns that #{flag} is deprecated before the parser runs it" do
      ARGV.replace(['--reconnect', flag])

      harness_class.new.process_argv

      notice = harness_class::LegacyLinkFlags.deprecation_message(flag)
      expect(events).to eq([:normalize!, :cli, [:log, notice], :execute])
    end
  end

  it 'says nothing for the flags that stay' do
    ARGV.replace(%w[--reconnect --no-gtk])

    harness_class.new.process_argv

    expect(events).to eq(%i[normalize! cli execute])
  end
end
