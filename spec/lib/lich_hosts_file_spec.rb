# frozen_string_literal: true

require 'rspec'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'json'

RSpec.describe 'Lich.find_hosts_file on Windows' do
  # Runs the real lib/lich.rb in a child process with Lich.windows? forced,
  # Win32::Registry replaced by spec/support/fake_win32_registry.rb, and a
  # File.exist? limited to the paths named in EXISTING, so the Windows branch
  # can be exercised on any host without leaking constants into the suite.
  let(:harness) do
    <<~'RUBY'
      require 'json'
      lich_rb, fake_registry = ARGV
      require fake_registry
      JOURNAL = []
      tcpip = ENV['DATABASEPATH'] ? { 'DataBasePath' => [2, ENV['DATABASEPATH'].dup] } : {}
      module Win32; end
      Win32.const_set(
        :Registry,
        FakeWin32Registry.build(native: { 'System\\CurrentControlSet\\Services\\Tcpip\\Parameters' => tcpip }, journal: JOURNAL)
      )
      EXISTING = ENV.fetch('EXISTING', '').split('|')
      File.singleton_class.prepend(Module.new { def exist?(path) = EXISTING.include?(path) })
      LICH_VERSION = 'test'
      require lich_rb
      def Lich.windows?(*) = true
      puts Lich.find_hosts_file.inspect
      puts JSON.generate(JOURNAL)
    RUBY
  end

  let(:tcpip_key) { 'System\\CurrentControlSet\\Services\\Tcpip\\Parameters' }

  def find_hosts_file(database_path:, existing:, windir: 'C:\Windows', systemroot: nil)
    env = {
      'DATABASEPATH' => database_path,
      'EXISTING'     => existing.join('|'),
      'windir'       => windir,
      'SYSTEMROOT'   => systemroot
    }
    stdout, stderr, status = Open3.capture3(
      env, RbConfig.ruby, '-e', harness,
      File.expand_path('../../lib/lich.rb', __dir__), File.expand_path('../support/fake_win32_registry.rb', __dir__)
    )
    expect(status.success?).to be(true), stderr
    result, journal = stdout.lines.map(&:strip)
    [result, JSON.parse(journal)]
  end

  # The lookup opens the Tcpip key read-only in the native view, reads
  # DataBasePath, and closes the key.
  def expect_read_only_lookup(journal)
    expect(journal).to eq(
      [['open', tcpip_key, 0x20019], ['read', tcpip_key, 'DataBasePath'], ['close', tcpip_key]]
    )
  end

  it 'expands %SystemRoot% in the registry DataBasePath' do
    hosts = 'C:\Windows\System32\drivers\etc\hosts'
    result, journal = find_hosts_file(database_path: '%SystemRoot%\System32\drivers\etc', existing: [hosts])
    expect(result).to eq(hosts.inspect)
    expect_read_only_lookup(journal)
  end

  it 'honours a relocated DataBasePath instead of the default location' do
    custom = 'C:\Windows\CustomHosts\hosts'
    default = 'C:\Windows\system32\drivers\etc\hosts'
    result, = find_hosts_file(database_path: '%SystemRoot%\CustomHosts', existing: [custom, default])
    expect(result).to eq(custom.inspect)
  end

  it 'expands the variable regardless of case' do
    hosts = 'C:\Windows\System32\drivers\etc\hosts'
    result, = find_hosts_file(database_path: '%systemroot%\System32\drivers\etc', existing: [hosts])
    expect(result).to eq(hosts.inspect)
  end

  it 'uses SYSTEMROOT when windir is unset' do
    hosts = 'E:\WINNT\System32\drivers\etc\hosts'
    result, = find_hosts_file(
      database_path: '%SystemRoot%\System32\drivers\etc', existing: [hosts], windir: nil, systemroot: 'E:\WINNT'
    )
    expect(result).to eq(hosts.inspect)
  end

  it 'uses a literal DataBasePath unchanged' do
    hosts = 'D:\hosts-dir\hosts'
    result, = find_hosts_file(database_path: 'D:\hosts-dir', existing: [hosts])
    expect(result).to eq(hosts.inspect)
  end

  it 'falls back to the windir default when the registry value is missing' do
    default = 'C:\Windows\system32\drivers\etc\hosts'
    result, journal = find_hosts_file(database_path: nil, existing: [default])
    expect(result).to eq(default.inspect)
    expect_read_only_lookup(journal)
  end

  it 'falls back to the windir default when the registry path has no hosts file' do
    default = 'C:\Windows\system32\drivers\etc\hosts'
    result, = find_hosts_file(database_path: '%SystemRoot%\Missing', existing: [default])
    expect(result).to eq(default.inspect)
  end

  it 'returns false when no candidate exists' do
    result, = find_hosts_file(database_path: '%SystemRoot%\System32\drivers\etc', existing: [])
    expect(result).to eq('false')
  end
end

RSpec.describe 'Lich.hosts_file= (--hosts-file / --hosts-dir)' do
  # The real lib/lich.rb in a child process: point Lich at a file, then run
  # modify_hosts and restore_hosts the way the game-port listener does.
  let(:harness) do
    <<~'RUBY'
      LICH_VERSION = 'test'
      require ARGV[0]
      def at_exit(*); end # the child exits right after; keep restore explicit
      Lich.hosts_file = ARGV[1]
      puts Lich.hosts_file.inspect
      puts Lich.modify_hosts('dr.simutronics.net').inspect
      puts File.exist?(ARGV[1]) ? File.binread(ARGV[1]).inspect : 'missing'
      Lich.restore_hosts
      puts File.exist?(ARGV[1]) ? File.binread(ARGV[1]).inspect : 'missing'
      puts File.exist?("#{ARGV[1]}.bak").inspect
    RUBY
  end

  def run_with(path)
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, '-e', harness, File.expand_path('../../lib/lich.rb', __dir__), path
    )
    expect(status.success?).to be(true), stderr
    stdout.lines.map(&:strip)
  end

  it 'edits and restores the given file instead of the system one' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'hosts')
      File.binwrite(path, "127.0.0.1\tlocalhost\n")

      chosen, modified, during, after, backup_left = run_with(path)

      expect(chosen).to eq(path.inspect)
      expect(modified).to eq('true')
      expect(during).to include('127.0.0.1\\t\\tdr.simutronics.net')
      expect(after).to eq("127.0.0.1\tlocalhost\n".inspect)
      expect(backup_left).to eq('false')
    end
  end

  it 'changes nothing when the given file does not exist' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'none', 'hosts')

      _, modified, during, after, backup_left = run_with(path)

      expect(modified).to eq('false')
      expect(during).to eq('missing')
      expect(after).to eq('missing')
      expect(backup_left).to eq('false')
    end
  end
end
