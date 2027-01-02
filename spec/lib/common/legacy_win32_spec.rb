# frozen_string_literal: true

require 'rspec'
require 'open3'
require 'json'
require 'rbconfig'

# lib/common/legacy_win32.rb is the Lich 4 Win32 module, deprecated a
# release ago and kept for one more (issue #2388): a call from a script logs
# a deprecation, and the methods only the removed link code used are gone.
# It binds Windows DLLs as it loads, so each example loads the real file in
# a child process with Lich.deprecated recorded.
RSpec.describe 'the deprecated Win32 module (lib/common/legacy_win32.rb)' do
  let(:shim) { File.expand_path('../../../lib/common/legacy_win32.rb', __dir__) }

  let(:init_rb) { File.expand_path('../../../lib/init.rb', __dir__) }

  # Runs +script+ with the shim's path as ARGV[0] and init.rb's as ARGV[1].
  # REMOVED_METHODS in +script+ becomes the list below, RECORDED_FIDDLE the
  # recording Fiddle stand-in.
  def run_child(script, env = {})
    script = script.gsub('REMOVED_METHODS', removed.inspect).gsub("RECORDED_FIDDLE\n", recorded_fiddle)
    stdout, stderr, status = Open3.capture3(env, RbConfig.ruby, '-e', script, shim, init_rb)
    expect(status.success?).to be(true), stderr
    JSON.parse(stdout.lines.last)
  end

  # Replaces Fiddle::Importer's dlload and extern at the boundary, so the
  # shim loads on any host: each binding records its calls and answers from
  # RETURNS. With NO_KERNEL32_ENUMPROCESSES set, kernel32 has no
  # EnumProcesses export (newer Windows exports it as K32EnumProcesses), so
  # binding it raises Fiddle::DLError as Fiddle would.
  let(:recorded_fiddle) do
    <<~'RUBY'
      require 'fiddle'
      require 'fiddle/import'
      BOUND = Hash.new { |hash, key| hash[key] = [] }
      CALLS = []
      RETURNS = { 'GetLastError' => 5, 'GetCurrentProcess' => -1, 'MessageBox' => 6, 'ShellExecute' => 42, 'EnumProcesses' => 1 }
      Fiddle::Importer.prepend(Module.new do
        def dlload(*libs)
          @recorded_lib = libs.first
        end

        def extern(signature, *)
          name = signature[/(\w+)\(/, 1]
          if @recorded_lib == 'kernel32' && name == 'EnumProcesses' && ENV['NO_KERNEL32_ENUMPROCESSES']
            raise Fiddle::DLError, "unknown symbol \"#{name}\""
          end

          BOUND[@recorded_lib] << name
          define_singleton_method(name) do |*args|
            CALLS << [name, *args]
            RETURNS.fetch(name, 0)
          end
        end
      end)
    RUBY
  end

  # The methods only the removed SGE/SAL link code used, and the XP helpers
  # removed two releases earlier.
  let(:removed) do
    %w[
      admin? isXP? GetVersionEx OpenProcessToken GetTokenInformation GetExitCodeProcess RegSetValueEx RegDeleteValue
    ]
  end

  # Any host, with the recording Fiddle stand-in.
  describe 'with the DLL bindings recorded' do
    let(:result) do
      run_child(<<~'RUBY')
        require 'json'
        RECORDED_FIDDLE
        LICH_VERSION = 'test'
        module Lich
          DEPRECATED = []
          def self.deprecated(*args, **options) = DEPRECATED << [*args, options]
        end
        load ARGV[0]
        results = {
          'GetLastError' => Win32.GetLastError,
          'GetCurrentProcess' => Win32.GetCurrentProcess,
          'MessageBox' => Win32.MessageBox(lpText: 'Install?', uType: Win32::MB_YESNO),
          'ShellExecute' => Win32.ShellExecute(lpOperation: 'open', lpFile: 'notes.txt'),
          'ShellExecuteEx' => Win32.ShellExecuteEx(lpVerb: 'open', lpFile: 'notes.txt'),
          'GetModuleFileName' => Win32.GetModuleFileName,
          'RegOpenKeyEx' => Win32.RegOpenKeyEx(hKey: Win32::HKEY_LOCAL_MACHINE, lpSubKey: 'Software', samDesired: Win32::KEY_READ),
          'RegQueryValueEx' => Win32.RegQueryValueEx(hKey: 7, lpValueName: 'Directory'),
          'RegCloseKey' => Win32.RegCloseKey(hKey: 7),
          'EnumProcesses' => Win32.EnumProcesses(cb: 8),
          'CreateProcess' => Win32.CreateProcess(lpApplicationName: 'Launcher.exe')
        }
        puts JSON.generate(
          bound: BOUND,
          calls: CALLS.select { |call| %w[MessageBox ShellExecute].include?(call.first) },
          results: results,
          deprecated: Lich::DEPRECATED,
          methods: Win32.singleton_class.instance_methods(false).map(&:to_s).sort,
          table: Win32::DEPRECATED_METHODS.keys.map(&:to_s).sort,
          removed: REMOVED_METHODS.select { |name| Win32.respond_to?(name) },
          private_constants: %i[DEPRECATION_WARNINGS LICH_LIB_DIR].select { |name| Win32.constants.include?(name) },
          constants: [Win32::MB_YESNO, Win32::IDIYES, Win32::KEY_WOW64_32KEY, Win32::REG_EXPAND_SZ]
        )
      RUBY
    end

    it 'no longer has the methods only the SGE/SAL link code used' do
      expect(result['removed']).to eq([])
    end

    it 'binds only the functions the remaining methods call' do
      expect(result['bound']).to eq(
        'kernel32' => %w[GetCurrentProcess GetModuleFileName GetLastError CreateProcess EnumProcesses],
        'user32'   => %w[MessageBox],
        'advapi32' => %w[RegOpenKeyEx RegQueryValueEx RegCloseKey],
        'shell32'  => %w[ShellExecuteEx ShellExecute]
      )
    end

    it 'lists every remaining method in DEPRECATED_METHODS, so none is left without a warning' do
      expect(result['methods']).to eq(result['table'])
    end

    it 'logs one deprecation per call from a script, naming the replacement and the calling line' do
      deprecated = result['deprecated']

      expect(deprecated.map(&:first)).to eq(result['results'].keys.map { |name| "Win32.#{name}" })
      replacements = deprecated.to_h { |entry| [entry[0], entry[1]] }
      expect(replacements).to include(
        'Win32.MessageBox'        => 'Lich.msgbox',
        'Win32.GetModuleFileName' => 'RbConfig.ruby',
        'Win32.ShellExecuteEx'    => 'Lich::Common::WindowsNative.shell_execute'
      )
      expect(deprecated.map { |entry| entry[2] }).to all(match(/\A-e:\d+:in /))
      expect(deprecated.map(&:last)).to all(eq('fe_log' => true))
    end

    it 'still runs each method as before, keyword arguments included' do
      expect(result['results']).to include(
        'GetLastError' => 5, 'GetCurrentProcess' => -1, 'MessageBox' => 6, 'ShellExecute' => 42,
        'RegOpenKeyEx' => { 'return' => 0, 'phkResult' => 0 }, 'RegCloseKey' => 0
      )
      expect(result['calls']).to eq(
        [['MessageBox', 0, 'Install?', 'Lich vtest', 4], ['ShellExecute', 0, 'open', 'notes.txt', 0, 0, 1]]
      )
    end

    it 'keeps the constants, and keeps its helpers private' do
      expect(result['constants']).to eq([4, 6, 0x0200, 2])
      expect(result['private_constants']).to eq([])
    end
  end

  describe "calls from Lich's own code" do
    let(:result) do
      run_child(<<~'RUBY')
        require 'json'
        RECORDED_FIDDLE
        LICH_VERSION = 'test'
        module Lich
          DEPRECATED = []
          def self.deprecated(*args, **) = DEPRECATED << args.first
        end
        load ARGV[0]
        lib_file = File.join(File.dirname(ARGV[1]), 'lich.rb')
        TOPLEVEL_BINDING.eval('Win32.GetModuleFileName; Win32.RegCloseKey(hKey: 7)', lib_file, 1)
        puts JSON.generate(from_lib: Lich::DEPRECATED)
      RUBY
    end

    it 'log nothing' do
      expect(result['from_lib']).to eq([])
    end
  end

  describe 'GetLastError' do
    it 'returns the error from before the warning, which can change it' do
      result = run_child(<<~'RUBY')
        require 'json'
        RECORDED_FIDDLE
        LICH_VERSION = 'test'
        module Lich
          # Writing to the frontend is a Windows call of its own, and can
          # clear the thread's last error.
          def self.deprecated(*, **) = RETURNS['GetLastError'] = 0
        end
        load ARGV[0]
        puts JSON.generate([Win32.GetLastError])
      RUBY

      expect(result).to eq([5])
    end
  end

  describe 'EnumProcesses where kernel32 does not export it' do
    it 'binds it from psapi instead, and still answers' do
      result = run_child(<<~'RUBY', 'NO_KERNEL32_ENUMPROCESSES' => '1')
        require 'json'
        RECORDED_FIDDLE
        LICH_VERSION = 'test'
        module Lich
          def self.deprecated(*, **); end
        end
        load ARGV[0]
        puts JSON.generate(bound: BOUND, result: Win32.EnumProcesses(cb: 8), psapi: Win32.const_defined?(:Psapi))
      RUBY

      expect(result['bound']['kernel32']).not_to include('EnumProcesses')
      expect(result['bound']['psapi']).to eq(%w[EnumProcesses])
      expect(result['psapi']).to be(true)
      expect(result['result']).to include('return' => 1)
    end
  end

  # init.rb's one line for the shim, lifted out and evaluated as init.rb
  # would (init.rb itself runs top to bottom and cannot be loaded here).
  describe 'the init.rb line that loads it' do
    def load_from_init(windows:)
      run_child(<<~'RUBY'.sub('WINDOWS_FLAG', windows.to_s))
        require 'json'
        RECORDED_FIDDLE
        LICH_VERSION = 'test'
        module Lich
          def self.windows?(*) = WINDOWS_FLAG
          def self.deprecated(*, **); end
        end
        line = File.read(ARGV[1])[/^require_relative 'common\/legacy_win32' if Lich\.windows\?\n/] ||
               abort('init.rb no longer has the line that loads the Win32 shim')
        TOPLEVEL_BINDING.eval(line, ARGV[1])
        puts JSON.generate([defined?(Win32::DEPRECATED_METHODS) ? true : false])
      RUBY
    end

    it 'loads the shim on Windows' do
      expect(load_from_init(windows: true)).to eq([true])
    end

    it 'does not load it elsewhere' do
      expect(load_from_init(windows: false)).to eq([false])
    end
  end

  # The real DLLs on a Windows runner (Windows File Handoff workflow).
  describe 'on native Windows', if: Gem.win_platform? do
    let(:result) do
      run_child(<<~'RUBY')
        require 'json'
        LICH_VERSION = 'test'
        module Lich
          DEPRECATED = []
          def self.deprecated(*args, **options) = DEPRECATED << args.first
        end
        load ARGV[0]
        key = Win32.RegOpenKeyEx(
          hKey: Win32::HKEY_LOCAL_MACHINE,
          lpSubKey: 'System\\CurrentControlSet\\Services\\Tcpip\\Parameters',
          samDesired: Win32::KEY_READ
        )
        value = Win32.RegQueryValueEx(hKey: key[:phkResult], lpValueName: 'DataBasePath')
        closed = Win32.RegCloseKey(hKey: key[:phkResult])
        processes = Win32.EnumProcesses(cb: 65_536)
        puts JSON.generate(
          enum_return: processes[:return],
          lists_this_process: processes[:pProcessIds].include?(Process.pid),
          enum_from_psapi: Win32.const_defined?(:Psapi),
          process: Win32.GetCurrentProcess,
          removed: REMOVED_METHODS.select { |name| Win32.respond_to?(name) },
          open: key[:return],
          data_base_path: value[:lpData],
          closed: closed,
          deprecated: Lich::DEPRECATED
        )
      RUBY
    end

    it 'reads the registry through the bindings, logging each call' do
      expect(result['open']).to eq(0)
      expect(result['data_base_path']).to match(/%SystemRoot%\\System32\\drivers\\etc/i)
      expect(result['closed']).to eq(0)
      expect(result['process']).to be_an(Integer)
      expect(result['deprecated']).to eq(
        %w[Win32.RegOpenKeyEx Win32.RegQueryValueEx Win32.RegCloseKey Win32.EnumProcesses Win32.GetCurrentProcess]
      )
    end

    it 'no longer has the removed methods' do
      expect(result['removed']).to eq([])
    end

    it 'lists this process through EnumProcesses, from kernel32 or psapi' do
      expect(result['enum_return']).not_to eq(0)
      expect(result['lists_this_process']).to be(true)
      puts "EnumProcesses bound from #{result['enum_from_psapi'] ? 'psapi' : 'kernel32'}"
    end
  end
end
