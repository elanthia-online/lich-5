# frozen_string_literal: true

require 'rspec'
require_relative '../../../lib/common/windows_registry'
require_relative '../../support/fake_win32_registry'

RSpec.describe Lich::Common::WindowsRegistry do
  let(:journal) { [] }
  let(:launcher_key) { 'Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command' }
  let(:key_read) { 0x20019 }

  def stub_registry(native: {}, wow32: {})
    stub_const('Win32::Registry', FakeWin32Registry.build(native: native, wow32: wow32, journal: journal))
  end

  describe '.read_string' do
    it 'reads a REG_SZ value read-only from the native view and closes the key' do
      stub_registry(native: { 'Software\\Example' => { 'Directory' => [1, 'C:\\Example'] } })

      expect(described_class.read_string('Software\\Example', 'Directory')).to eq('C:\\Example')
      expect(journal).to eq(
        [[:open, 'Software\\Example', key_read], [:read, 'Software\\Example', 'Directory'], [:close, 'Software\\Example']]
      )
    end

    it 'opens the 32-bit view with KEY_WOW64_32KEY when asked' do
      stub_registry(
        native: { launcher_key => { '' => [1, 'native'] } },
        wow32: { launcher_key => { '' => [1, '"C:\\Simu\\Launcher.exe" %1'] } }
      )

      expect(described_class.read_string(launcher_key, '', view: 32)).to eq('"C:\\Simu\\Launcher.exe" %1')
      expect(journal.first).to eq([:open, launcher_key, key_read | 0x0200])
    end

    it 'reads the default value when no value name is given' do
      stub_registry(native: { launcher_key => { '' => [1, 'default'], 'RealCommand' => [1, 'real'] } })

      expect(described_class.read_string(launcher_key)).to eq('default')
    end

    it 'returns REG_EXPAND_SZ data unexpanded' do
      stub_registry(native: { 'Tcpip' => { 'DataBasePath' => [2, '%SystemRoot%\\System32\\drivers\\etc'] } })

      expect(described_class.read_string('Tcpip', 'DataBasePath')).to eq('%SystemRoot%\\System32\\drivers\\etc')
    end

    it 'returns nil for a key that does not exist' do
      stub_registry

      expect(described_class.read_string(launcher_key, '', view: 32)).to be_nil
    end

    it 'returns nil for a value that does not exist, and still closes the key' do
      stub_registry(wow32: { launcher_key => {} })

      expect(described_class.read_string(launcher_key, 'RealCommand', view: 32)).to be_nil
      expect(journal.last).to eq([:close, launcher_key])
    end

    it 'returns nil for a value that is not a string' do
      stub_registry(native: { 'Software\\Example' => { 'Count' => [4, 7], 'List' => [7, %w[a b]] } })

      expect(described_class.read_string('Software\\Example', 'Count')).to be_nil
      expect(described_class.read_string('Software\\Example', 'List')).to be_nil
    end

    it 'returns nil for a value type win32/registry cannot read' do
      registry = FakeWin32Registry.build(native: { 'Software\\Example' => {} }, journal: journal)
      key = FakeWin32Registry::Key.new('Software\\Example', {}, journal)
      allow(key).to receive(:read).and_raise(TypeError, 'Type REG_LINK is not supported.')
      allow(registry::HKEY_LOCAL_MACHINE).to receive(:open).and_yield(key)
      stub_const('Win32::Registry', registry)

      expect(described_class.read_string('Software\\Example', 'Link')).to be_nil
    end

    it 'rejects a view other than native or 32-bit' do
      stub_registry

      expect { described_class.read_string(launcher_key, '', view: 64) }.to raise_error(KeyError)
      expect(journal).to be_empty
    end

    it 'returns nil and logs the reason when win32/registry cannot be loaded' do
      hide_const('Win32')
      logged = []
      allow(Lich).to receive(:log) { |message| logged << message }
      allow(described_class).to receive(:require).with('win32/registry')
                                                 .and_raise(LoadError, 'cannot load such file -- win32/registry')

      expect(described_class.read_string(launcher_key)).to be_nil
      expect(logged).to eq(['error: cannot read the Windows registry: cannot load such file -- win32/registry'])
    end
  end

  # The real registry on a Windows runner (Windows File Handoff workflow).
  describe 'against the Windows registry', if: Gem.win_platform? do
    let(:tcpip) { 'System\\CurrentControlSet\\Services\\Tcpip\\Parameters' }
    let(:current_version) { 'Software\\Microsoft\\Windows\\CurrentVersion' }

    it 'reads the hosts directory from the Tcpip parameters, unexpanded' do
      expect(described_class.read_string(tcpip, 'DataBasePath')).to match(/\A%SystemRoot%\\System32\\drivers\\etc\z/i)
    end

    it 'reads the 32-bit view with view: 32 and the native one without', if: RUBY_PLATFORM.start_with?('x64') do
      expect(described_class.read_string(current_version, 'ProgramFilesDir', view: 32)).to match(/Program Files \(x86\)\z/)
      expect(described_class.read_string(current_version, 'ProgramFilesDir')).to match(/Program Files\z/)
    end

    it 'returns nil for a key or value that does not exist' do
      expect(described_class.read_string('Software\\Lich5 spec key that does not exist', '')).to be_nil
      expect(described_class.read_string(tcpip, 'Lich5 spec value that does not exist')).to be_nil
    end
  end
end
