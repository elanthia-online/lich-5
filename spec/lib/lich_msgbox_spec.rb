# frozen_string_literal: true

require 'rspec'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

RSpec.describe 'Lich.msgbox without a graphical toolkit' do
  # Each child runs as if on Windows (a MinGW RUBY_PLATFORM), then forces
  # Lich.windows? false after loading lib/lich. On a real Windows host the
  # platform alone would send Lich.msgbox to the native box, which opens a
  # real dialog and waits for a click; forcing it keeps these examples on the
  # non-Windows path on every host. The desktop-launch example forces it back
  # to true, and the Windows examples below use their own recorder.
  it 'reports bootstrap errors on stderr without loading GTK' do
    source = <<~'SOURCE'
      Object.send(:remove_const, :RUBY_PLATFORM)
      RUBY_PLATFORM = 'x64-mingw-ucrt'
      LICH_VERSION = 'test'
      require ARGV[0]
      def Lich.windows?(*) = false
      puts Lich.msgbox(message: 'Unavailable frontend').inspect
      abort 'GTK loaded' if defined?(Gtk)
    SOURCE
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, '-e', source, File.expand_path('../../lib/lich.rb', __dir__)
    )

    expect(status.success?).to be(true), stderr
    expect(stdout.strip).to eq('nil')
    expect(stderr.strip).to eq('Unavailable frontend')
  end

  %w[open closed broken_pipe].each do |terminal|
    it "retains logged errors with #{terminal} terminal output and no game-client writes" do
      source = <<~'SOURCE'
        require 'stringio'
        Object.send(:remove_const, :RUBY_PLATFORM)
        RUBY_PLATFORM = 'x64-mingw-ucrt'
        LICH_VERSION = 'test'
        require ARGV[0]
        def Lich.windows?(*) = false
        $stdout = StringIO.new
        if ARGV[2] == 'closed'
          STDOUT.close
        elsif ARGV[2] == 'broken_pipe'
          reader, writer = IO.pipe
          reader.close
          STDOUT.reopen(writer)
          writer.close
        end
        File.open(ARGV[1], 'w') do |log|
          $stderr = log
          result = Lich.msgbox(message: 'Unavailable frontend: synthetic detail')
          abort 'unexpected dialog response' unless result.nil?
          abort 'notice sent to game client' unless $stdout.string.empty?
          abort 'GTK loaded' if defined?(Gtk)
        end
        $stderr = STDERR
      SOURCE
      Dir.mktmpdir('lich-msgbox') do |directory|
        log_path = File.join(directory, 'debug.log')
        stdout, stderr, status = Open3.capture3(
          RbConfig.ruby, '-e', source, File.expand_path('../../lib/lich.rb', __dir__), log_path, terminal
        )

        expect(status.success?).to be(true), stderr
        expect(stderr).to be_empty
        expect(File.read(log_path)).to eq("Unavailable frontend: synthetic detail\n")
        if terminal == 'open'
          expect(stdout).to eq("Lich encountered an error. See the debug log: #{log_path}\n")
        else
          expect(stdout).to be_empty
        end
      end
    end
  end

  it 'reports a bare string on stderr without loading GTK' do
    source = <<~'SOURCE'
      Object.send(:remove_const, :RUBY_PLATFORM)
      RUBY_PLATFORM = 'x64-mingw-ucrt'
      LICH_VERSION = 'test'
      require ARGV[0]
      def Lich.windows?(*) = false
      puts Lich.msgbox('Unavailable frontend').inspect
      abort 'GTK loaded' if defined?(Gtk)
    SOURCE
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, '-e', source, File.expand_path('../../lib/lich.rb', __dir__)
    )
    expect(status.success?).to be(true), stderr
    expect(stdout.strip).to eq('nil')
    expect(stderr.strip).to eq('Unavailable frontend')
  end

  # Non-Windows errors reach a desktop launch through the GemCheck alert helpers.
  # The helper is a recording stub here: no real dialog is ever shown.
  describe 'with no terminal attached' do
    def run_msgbox(setup, call)
      source = <<~SOURCE
        Object.send(:remove_const, :RUBY_PLATFORM)
        RUBY_PLATFORM = 'x64-mingw-ucrt'
        LICH_VERSION = 'test'
        require ARGV[0]
        def Lich.windows?(*) = false
        #{setup}
        puts "result=\#{#{call}.inspect}"
      SOURCE
      Open3.capture3(RbConfig.ruby, '-e', source, File.expand_path('../../lib/lich.rb', __dir__))
    end

    let(:recording_helper) do
      <<~'SETUP'
        module Lich; module GemCheck
          def self.show_notice(body, title:) = puts("notice title=#{title} body=#{body}")
        end; end
      SETUP
    end

    it 'shows an error through the helper and keeps the terminal message and result' do
      stdout, stderr, status = run_msgbox(recording_helper, "Lich.msgbox(message: 'Startup failed', icon: :error)")

      expect(status.success?).to be(true), stderr
      expect(stdout).to eq("notice title=Lich vtest body=Startup failed\nresult=nil\n")
      expect(stderr.strip).to eq('Startup failed')
    end

    it 'uses one Windows notification and retains fatal exit, log and cleanup on desktop launch' do
      setup = <<~'SETUP'
        require 'json'
        require File.expand_path('main/webui_startup', File.dirname(ARGV[0]))
        require File.expand_path('common/windows_native', File.dirname(ARGV[0]))
        # Windows without the Lich 4 Win32 module, as once init.rb no longer defines it.
        def Lich.windows?(*) = true
        Lich::Common::WindowsNative.define_singleton_method(:message_box) { |**| ($dialogs += 1; :ok) }
        module Lich; module GemCheck
          def self.show_notice(*) = ($helper_notices += 1)
        end; end
        $dialogs = $helper_notices = 0
        STDOUT.define_singleton_method(:isatty) { false }
        STDERR.define_singleton_method(:isatty) { false }
        logs = []
        Lich.define_singleton_method(:log) { |message| logs << message }
        launcher = Object.new
        launcher.define_singleton_method(:start) do
          # The launcher's default recovery notifier uses this native message box.
          Lich.msgbox(message: 'host failed', icon: :warning)
          self
        end
        launcher.define_singleton_method(:await_launch) { nil }
        launcher.define_singleton_method(:failure) { 'host failed' }
        launcher.define_singleton_method(:close_at_exit) { @closed = true }
        begin
          Lich::Main::WebUIStartup.await(launcher)
        rescue SystemExit => error
          puts JSON.generate(dialogs: $dialogs, helpers: $helper_notices, exit: error.status,
                             logs: logs, closed: launcher.instance_variable_get(:@closed))
        end
      SETUP
      stdout, stderr, status = run_msgbox(setup, 'nil')

      expect(status.success?).to be(true), stderr
      expect(JSON.parse(stdout.lines.first)).to eq(
        'dialogs' => 1, 'helpers' => 0, 'exit' => 1,
        'logs' => ['error: host failed'], 'closed' => true
      )
    end

    it 'shows an error through the helper off Windows even when ::Win32 is defined' do
      stdout, stderr, status = run_msgbox("module Win32; end\n#{recording_helper}",
                                          "Lich.msgbox(message: 'Startup failed', icon: :error)")

      expect(status.success?).to be(true), stderr
      expect(stdout).to eq("notice title=Lich vtest body=Startup failed\nresult=nil\n")
    end

    it 'passes an explicit title to the helper' do
      stdout, = run_msgbox(recording_helper, "Lich.msgbox(message: 'Startup failed', title: 'Custom', icon: :error)")

      expect(stdout).to include('notice title=Custom body=Startup failed')
    end

    it 'does not call the helper for a message that is not an error' do
      stdout, stderr, status = run_msgbox(recording_helper, "Lich.msgbox(message: 'Heads up', icon: :warning)")

      expect(status.success?).to be(true), stderr
      expect(stdout).to eq("result=nil\n")
      expect(stderr.strip).to eq('Heads up')
    end

    it 'does not call the helper when stdout or stderr is a terminal' do
      %w[STDOUT STDERR].each do |stream|
        setup = "#{recording_helper}\n#{stream}.define_singleton_method(:isatty) { true }"
        stdout, stderr, status = run_msgbox(setup, "Lich.msgbox(message: 'Startup failed', icon: :error)")

        expect(status.success?).to be(true), stderr
        expect(stdout).to eq("result=nil\n")
        expect(stderr.strip).to eq('Startup failed')
      end
    end

    it 'falls back to the terminal and log output when no helper is loaded' do
      stdout, stderr, status = run_msgbox('', "Lich.msgbox(message: 'Startup failed', icon: :error)")

      expect(status.success?).to be(true), stderr
      expect(stdout).to eq("result=nil\n")
      expect(stderr.strip).to eq('Startup failed')
    end

    it 'falls back to the terminal and log output when the helper fails' do
      setup = 'module Lich; module GemCheck; def self.show_notice(*, **) = raise(IOError, "no display"); end; end'
      stdout, stderr, status = run_msgbox(setup, "Lich.msgbox(message: 'Startup failed', icon: :error)")

      expect(status.success?).to be(true), stderr
      expect(stdout).to eq("result=nil\n")
      expect(stderr.strip).to eq('Startup failed')
    end
  end
end

RSpec.describe 'Lich.msgbox on Windows' do
  # The real lib/lich.rb in a child process, with Lich.windows? forced and the
  # user32 binding replaced by a recorder, so the spec sees exactly what Lich
  # would pass to MessageBox. No Win32 constant exists unless asked for: the
  # Lich 4.4 configuration check in init.rb calls Lich.msgbox before init.rb
  # defines Win32.
  let(:harness) do
    <<~'RUBY'
      require 'json'
      LICH_VERSION = 'test'
      lib, args_json, returns, platform = ARGV
      module Win32; end if platform == 'posix-win32'
      require File.join(lib, 'lich.rb')
      require File.join(lib, 'common', 'windows_native.rb')
      WINDOWS = platform == 'windows'
      def Lich.windows?(*) = WINDOWS
      CALLS = []
      user32 = Module.new
      user32.define_singleton_method(:MessageBoxW) do |*args|
        CALLS << args.map { |arg| arg.is_a?(String) ? arg.encode('UTF-8').chomp("\0") : arg }
        Integer(returns)
      end
      Lich::Common::WindowsNative.define_singleton_method(:user32) { user32 }
      args = JSON.parse(args_json, symbolize_names: true)
      %i[buttons icon].each { |key| args[key] = args[key].to_sym if args[key] }
      args = args[:message] if args[:bare]
      result = Lich.msgbox(args)
      puts JSON.generate(result: result, calls: CALLS)
    RUBY
  end

  def msgbox(args, returns: 1, platform: 'windows')
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, '-e', harness, File.expand_path('../../lib', __dir__), JSON.generate(args), returns.to_s, platform
    )
    expect(status.success?).to be(true), stderr
    JSON.parse(stdout.lines.last)
  end

  it 'shows the native message box with the default title before init.rb defines Win32' do
    result = msgbox({ message: 'Lich needs sqlite3' })

    expect(result).to eq('result' => 'ok', 'calls' => [[nil, 'Lich needs sqlite3', 'Lich vtest', 0x00]])
  end

  it 'passes the buttons, icon and title, and maps the button pressed' do
    result = msgbox({ message: 'Install?', title: 'Setup', buttons: 'yes_no', icon: 'question' }, returns: 7)

    expect(result).to eq('result' => 'no', 'calls' => [[nil, 'Install?', 'Setup', 0x24]])
  end

  it 'accepts a bare string as the message' do
    result = msgbox({ bare: true, message: 'plain' }, returns: 2)

    expect(result).to eq('result' => 'cancel', 'calls' => [[nil, 'plain', 'Lich vtest', 0x00]])
  end

  it 'shows no native message box off Windows, even when ::Win32 is defined' do
    result = msgbox({ message: 'hello' }, platform: 'posix-win32')

    expect(result).to eq('result' => nil, 'calls' => [])
  end
end
