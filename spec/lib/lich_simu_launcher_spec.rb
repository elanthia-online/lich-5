# frozen_string_literal: true

require 'rspec'
require 'open3'
require 'json'
require 'rbconfig'

RSpec.describe 'Lich.get_simu_launcher on Windows' do
  # Runs the real lib/lich.rb in a child process with Lich.windows? forced
  # and Win32::Registry replaced by spec/support/fake_win32_registry.rb. The
  # registry data arrives as JSON: { "native" => {...}, "wow32" => {...} },
  # each subkey => { value name => [type, data] }.
  let(:harness) do
    <<~'RUBY'
      require 'json'
      lich_rb, fake_registry, data = ARGV
      require fake_registry
      JOURNAL = []
      views = JSON.parse(data)
      module Win32; end
      Win32.const_set(:Registry, FakeWin32Registry.build(native: views['native'], wow32: views['wow32'], journal: JOURNAL))
      LICH_VERSION = 'test'
      require lich_rb
      def Lich.windows?(*) = true
      puts JSON.generate(result: Lich.get_simu_launcher, journal: JOURNAL)
    RUBY
  end

  let(:key) { 'Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command' }
  let(:launcher) { '"C:\\Program Files (x86)\\Simutronics\\Launcher.exe" /S %1' }
  let(:read_32) { 0x20019 | 0x0200 }

  def get_simu_launcher(native: {}, wow32: {})
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, '-e', harness,
      File.expand_path('../../lib/lich.rb', __dir__), File.expand_path('../support/fake_win32_registry.rb', __dir__),
      JSON.generate('native' => native, 'wow32' => wow32)
    )
    expect(status.success?).to be(true), stderr
    JSON.parse(stdout.lines.last)
  end

  it 'prefers RealCommand, read read-only from the 32-bit view' do
    result = get_simu_launcher(wow32: { key => { 'RealCommand' => [1, launcher], '' => [1, 'lich.rbw %1'] } })

    expect(result['result']).to eq(launcher)
    expect(result['journal']).to eq([['open', key, read_32], ['read', key, 'RealCommand'], ['close', key]])
  end

  it 'falls back to the default value when RealCommand is missing' do
    result = get_simu_launcher(wow32: { key => { '' => [1, launcher] } })

    expect(result['result']).to eq(launcher)
    expect(result['journal'].select { |entry| entry.first == 'read' }).to eq([['read', key, 'RealCommand'], ['read', key, '']])
    expect(result['journal'].count { |entry| entry.first == 'close' }).to eq(2)
  end

  it 'falls back to the default value when RealCommand is empty' do
    result = get_simu_launcher(wow32: { key => { 'RealCommand' => [1, ''], '' => [1, launcher] } })

    expect(result['result']).to eq(launcher)
  end

  it 'does not read the 64-bit view, where the 32-bit launcher is not registered' do
    result = get_simu_launcher(native: { key => { '' => [1, launcher] } })

    expect(result['result']).to be_nil
    expect(result['journal'].map { |entry| entry[2] if entry.first == 'open' }.compact.uniq).to eq([read_32])
  end

  it 'returns nil when no launcher is registered' do
    expect(get_simu_launcher['result']).to be_nil
  end
end

# The real registry on a Windows host: the Windows File Handoff workflow's
# runner, or a developer's PC. The runner has no Simutronics launcher, so
# Lich must say so rather than raise; a PC with SGE installed has one, and
# the lookup must return its command. The missing-key case on every host is
# the fake registry's 'returns nil when no launcher is registered' above.
RSpec.describe 'Lich registry lookups on a native Windows host', if: Gem.win_platform? do
  let(:harness) do
    <<~'RUBY'
      require 'json'
      LICH_VERSION = 'test'
      require ARGV[0]
      hosts = Lich.find_hosts_file
      puts JSON.generate(launcher: Lich.get_simu_launcher, hosts: hosts, hosts_exist: hosts && File.exist?(hosts))
    RUBY
  end

  let(:result) do
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, '-e', harness, File.expand_path('../../lib/lich.rb', __dir__))
    expect(status.success?).to be(true), stderr
    JSON.parse(stdout.lines.last)
  end

  it 'reads the SGE launcher without raising: none, or a command that takes the launch file' do
    expect(result['launcher']).to be_nil.or(include('%1'))
  end

  it 'finds no SGE launcher on the GitHub Actions runner, whose image has none',
     if: Gem.win_platform? && ENV['GITHUB_ACTIONS'] == 'true' do
    expect(result['launcher']).to be_nil
  end

  it 'finds the hosts file the registry names' do
    expect(result['hosts']).to match(/\\System32\\drivers\\etc\\hosts\z/i)
    expect(result['hosts_exist']).to be(true)
  end
end
