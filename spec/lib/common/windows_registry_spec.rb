# frozen_string_literal: true

require 'rspec'
require_relative '../../../lib/common/windows_registry'
require_relative '../../support/fake_win32_registry'

RSpec.describe Lich::Common::WindowsRegistry do
  let(:journal) { [] }
  let(:launcher_key) { 'Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command' }
  let(:key_read) { 0x20019 }

  def stub_registry(native: {}, wow32: {}, writable: true, readable: true)
    stub_const('Win32::Registry', FakeWin32Registry.build(native: native, wow32: wow32, journal: journal, writable: writable, readable: readable))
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

  describe '.string_state' do
    let(:sge_key) { 'Software\\Simutronics\\Launcher' }

    it 'reports a non-empty string as present, from the 32-bit view with view: 32' do
      stub_registry(wow32: { sge_key => { 'RealDirectory' => [1, 'C:\\Simu\\'] } })

      expect(described_class.string_state(sge_key, 'RealDirectory', view: 32)).to eq(:present)
      expect(journal.first).to eq([:open, sge_key, key_read | 0x0200])
    end

    it 'reads without asking for write access, so a process that is not elevated can still tell' do
      stub_registry(wow32: { sge_key => { 'RealDirectory' => [2, '%ProgramFiles%\\Simu\\'] } }, writable: false)

      expect(described_class.string_state(sge_key, 'RealDirectory', view: 32)).to eq(:present)
    end

    it 'reports a missing key, a missing value, an empty string or a non-string as absent' do
      stub_registry
      expect(described_class.string_state(sge_key, 'RealDirectory', view: 32)).to eq(:absent)

      stub_registry(wow32: { sge_key => { 'Directory' => [1, 'C:\\Simu\\'] } }, writable: false)
      expect(described_class.string_state(sge_key, 'RealDirectory', view: 32)).to eq(:absent)

      stub_registry(wow32: { sge_key => { 'RealDirectory' => [1, ''], 'Count' => [4, 3] } })
      expect(described_class.string_state(sge_key, 'RealDirectory', view: 32)).to eq(:absent)
      expect(described_class.string_state(sge_key, 'Count', view: 32)).to eq(:absent)
    end

    it 'reports unreadable, not absent, when the key cannot be opened even to read' do
      stub_registry(wow32: { sge_key => { 'RealDirectory' => [1, 'C:\\Simu\\'] } }, writable: false, readable: false)

      expect(described_class.string_state(sge_key, 'RealDirectory', view: 32)).to eq(:unreadable)
    end

    it 'reports unreadable for any other registry error' do
      stub_registry(wow32: { sge_key => { 'RealDirectory' => [1, 'C:\\Simu\\'] } })
      allow(Win32::Registry::HKEY_LOCAL_MACHINE).to receive(:open).and_raise(Win32::Registry::Error.new(87))

      expect(described_class.string_state(sge_key, 'RealDirectory', view: 32)).to eq(:unreadable)
    end

    it 'reports unreadable when win32/registry cannot be loaded' do
      hide_const('Win32')
      allow(Lich).to receive(:log)
      allow(described_class).to receive(:require).with('win32/registry').and_raise(LoadError, 'no win32/registry')

      expect(described_class.string_state(sge_key, 'RealDirectory', view: 32)).to eq(:unreadable)
    end

    it 'closes the key it opened' do
      stub_registry(wow32: { sge_key => { 'RealDirectory' => [1, 'C:\\Simu\\'] } })

      described_class.string_state(sge_key, 'RealDirectory', view: 32)

      expect(journal.last).to eq([:close, sge_key])
    end
  end

  describe '.move_string' do
    let(:sge_key) { 'Software\\Simutronics\\Launcher' }
    let(:key_write) { 0x20019 | 0x20006 | 0x0200 }
    let(:linked) { { sge_key => { 'Directory' => [1, '"C:\\Ruby\\rubyw.exe" "C:\\Lich5\\lich.rbw" '], 'RealDirectory' => [1, 'C:\\Simu\\'] } } }

    it 'writes the value under its new name, deletes the old one and closes the key, in the 32-bit view' do
      stub_registry(wow32: linked)

      expect(described_class.move_string(sge_key, from: 'RealDirectory', to: 'Directory', view: 32)).to eq(:moved)
      expect(linked[sge_key]).to eq('Directory' => [1, 'C:\\Simu\\'])
      expect(journal).to eq(
        [
          [:open, sge_key, key_write], [:read, sge_key, 'RealDirectory'],
          [:write, sge_key, 'Directory', 1, 'C:\\Simu\\'], [:delete, sge_key, 'RealDirectory'], [:close, sge_key]
        ]
      )
    end

    it "writes to the key's default value for ''" do
      values = { launcher_key => { '' => [1, 'lich.rbw %1'], 'RealCommand' => [2, '"%ProgramFiles%\\Simu\\Launcher.exe" %1'] } }
      stub_registry(wow32: values)

      expect(described_class.move_string(launcher_key, from: 'RealCommand', to: '', view: 32)).to eq(:moved)
      expect(values[launcher_key]).to eq('' => [2, '"%ProgramFiles%\\Simu\\Launcher.exe" %1'])
    end

    it 'changes nothing when the value to move is missing or empty' do
      stub_registry(wow32: { sge_key => { 'Directory' => [1, 'C:\\Simu\\'], 'RealDirectory' => [1, ''] } })
      expect(described_class.move_string(sge_key, from: 'RealDirectory', to: 'Directory', view: 32)).to eq(:absent)

      stub_registry(wow32: { sge_key => { 'Directory' => [1, 'C:\\Simu\\'] } })
      expect(described_class.move_string(sge_key, from: 'RealDirectory', to: 'Directory', view: 32)).to eq(:absent)
      expect(journal.map(&:first)).not_to include(:write, :delete)
    end

    it 'reports a missing key as absent' do
      stub_registry

      expect(described_class.move_string(sge_key, from: 'RealDirectory', to: 'Directory', view: 32)).to eq(:absent)
    end

    it 'reports denied when the key cannot be opened for writing, as when Lich is not elevated' do
      stub_registry(wow32: linked, writable: false)

      expect(described_class.move_string(sge_key, from: 'RealDirectory', to: 'Directory', view: 32)).to eq(:denied)
      expect(linked[sge_key].keys).to eq(%w[Directory RealDirectory])
    end

    it 'reports failed for any other registry error' do
      stub_registry(wow32: linked)
      allow(Win32::Registry::HKEY_LOCAL_MACHINE).to receive(:open).and_raise(Win32::Registry::Error.new(87))

      expect(described_class.move_string(sge_key, from: 'RealDirectory', to: 'Directory', view: 32)).to eq(:failed)
    end

    it 'reports failed when win32/registry cannot be loaded' do
      hide_const('Win32')
      allow(Lich).to receive(:log)
      allow(described_class).to receive(:require).with('win32/registry').and_raise(LoadError, 'no win32/registry')

      expect(described_class.move_string(sge_key, from: 'RealDirectory', to: 'Directory', view: 32)).to eq(:failed)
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

    it 'tells a present string from a missing key or value with string_state, which the unlink relies on' do
      expect(described_class.string_state(tcpip, 'DataBasePath')).to eq(:present)
      expect(described_class.string_state('Software\\Lich5 spec key that does not exist', '', view: 32)).to eq(:absent)
      expect(described_class.string_state(tcpip, 'Lich5 spec value that does not exist')).to eq(:absent)
    end

    # Writes HKEY_LOCAL_MACHINE, so only on the disposable, elevated
    # GitHub Actions runner; a scratch key is created and removed. The
    # context's if: replaces the group's, so it repeats Gem.win_platform?.
    context 'on the GitHub Actions runner', if: Gem.win_platform? && ENV['GITHUB_ACTIONS'] == 'true' do
      let(:scratch) { 'Software\\Lich5 move_string spec' }

      before do
        require 'win32/registry'
        Win32::Registry::HKEY_LOCAL_MACHINE.create(scratch, Win32::Registry::KEY_ALL_ACCESS | 0x0200) do |reg|
          reg.write_s('Directory', 'lich')
          reg.write_s('RealDirectory', 'C:\\Simu\\')
          reg.write('', Win32::Registry::REG_SZ, 'lich %1')
          reg.write('RealCommand', Win32::Registry::REG_EXPAND_SZ, '%ProgramFiles%\\Simu %1')
        end
      end

      after do
        Win32::Registry::HKEY_LOCAL_MACHINE.open('Software', Win32::Registry::KEY_ALL_ACCESS | 0x0200) do |reg|
          reg.delete_key('Lich5 move_string spec', true)
        end
      end

      it 'moves a named value and the default value in the 32-bit view' do
        expect(described_class.move_string(scratch, from: 'RealDirectory', to: 'Directory', view: 32)).to eq(:moved)
        expect(described_class.move_string(scratch, from: 'RealCommand', to: '', view: 32)).to eq(:moved)

        expect(described_class.read_string(scratch, 'Directory', view: 32)).to eq('C:\\Simu\\')
        expect(described_class.read_string(scratch, '', view: 32)).to eq('%ProgramFiles%\\Simu %1')
        expect(described_class.read_string(scratch, 'RealDirectory', view: 32)).to be_nil
        expect(described_class.move_string(scratch, from: 'RealDirectory', to: 'Directory', view: 32)).to eq(:absent)
      end
    end
  end
end
