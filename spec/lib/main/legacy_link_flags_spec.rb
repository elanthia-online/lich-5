# frozen_string_literal: true

require 'rspec'
require 'stringio'
require 'sqlite3'
require_relative '../../../lib/main/legacy_link_flags'
# Loaded now so the require in read_link_value is a no-op and the stand-in
# below is what answers.
require_relative '../../../lib/common/windows_registry'
require_relative '../../support/fake_win32_registry'

RSpec.describe Lich::Main::LegacyLinkFlags do
  # The real module, taken before the examples replace Lich with a stand-in.
  windows_registry = Lich::Common::WindowsRegistry

  let(:link_flags) { %w[--link-to-sge --link-to-sal --install] }
  let(:unlink_flags) { %w[--unlink-from-sge --unlink-from-sal --uninstall] }
  let(:logged) { [] }

  # A stdout that is, or is not, a terminal.
  def terminal(tty)
    io = StringIO.new
    io.define_singleton_method(:isatty) { tty }
    io
  end

  before do
    lich = Module.new
    log = logged
    lich.define_singleton_method(:log) { |message| log << message }
    stub_const('Lich', lich)
  end

  describe '.removed?' do
    it 'matches each of the three link flags exactly' do
      expect(link_flags.map { |flag| described_class.removed?(flag) }).to all(be(true))
    end

    it 'does not match the unlink flags, other arguments, other spellings, or values' do
      (unlink_flags + %w[--link-to-sge=1 --LINK-TO-SGE --install-dir --sal --linked -g --unlink]).each do |arg|
        expect(described_class.removed?(arg)).to be(false), arg
      end
    end
  end

  describe '.deprecated?' do
    it 'matches each of the three unlink flags exactly' do
      expect(unlink_flags.map { |flag| described_class.deprecated?(flag) }).to all(be(true))
    end

    it 'does not match the link flags, other arguments, other spellings, or values' do
      (link_flags + %w[--uninstall=1 --UNINSTALL --unlink --unlink-from-sge-now]).each do |arg|
        expect(described_class.deprecated?(arg)).to be(false), arg
      end
    end
  end

  describe '.removal_message' do
    it 'names the flag, says it did nothing, offers what replaces it and links the issue' do
      message = described_class.removal_message('--install')

      expect(message).to start_with('warning: --install has been removed from Lich and did nothing.')
      expect(message).to include('Lich login window', 'Saga', 'https://github.com/elanthia-online/lich-5/issues/2388')
    end

    it 'tells a player with an older link that it keeps working, and that --uninstall still undoes it' do
      expect(described_class.removal_message('--link-to-sal')).to include('keeps working', 'run Lich once with --uninstall')
    end
  end

  describe '.deprecation_message' do
    it 'names the flag, says it will be removed, that it still works, and links the issue' do
      message = described_class.deprecation_message('--uninstall')

      expect(message).to start_with('warning: --uninstall is deprecated and will be removed in a future Lich release.')
      expect(message).to include('still undoes a link', 'Lich login window', 'Saga', 'https://github.com/elanthia-online/lich-5/issues/2388')
    end
  end

  describe '.warn_if_removed and .warn_if_deprecated' do
    it 'log the notice and print it to a terminal' do
      out = terminal(true)

      expect(described_class.warn_if_removed('--install', out: out)).to be(true)
      expect(described_class.warn_if_deprecated('--uninstall', out: out)).to be(true)

      expected = [described_class.removal_message('--install'), described_class.deprecation_message('--uninstall')]
      expect(logged).to eq(expected)
      expect(out.string).to eq(expected.map { |line| "#{line}\n" }.join)
    end

    it 'only log when stdout is not a terminal (rubyw, a shortcut)' do
      out = terminal(false)

      described_class.warn_if_removed('--link-to-sge', out: out)
      described_class.warn_if_deprecated('--unlink-from-sal', out: out)

      expect(logged.size).to eq(2)
      expect(out.string).to be_empty
    end

    it 'write nothing for the other kind of flag, or any other argument' do
      out = terminal(true)

      expect(described_class.warn_if_removed('--uninstall', out: out)).to be(false)
      expect(described_class.warn_if_deprecated('--install', out: out)).to be(false)
      expect(described_class.warn_if_removed('--reconnect', out: out)).to be(false)

      expect(logged).to be_empty
      expect(out.string).to be_empty
    end
  end

  describe '.notice_if_linked' do
    let(:sge_key) { 'Software\\Simutronics\\Launcher' }
    let(:sal_key) { 'Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command' }
    let(:registry_values) { {} }
    let(:registry_reads) { [] }
    let(:dialogs) { [] }
    let(:db) do
      SQLite3::Database.new(':memory:').tap do |d|
        d.execute('CREATE TABLE lich_settings (name TEXT NOT NULL, value TEXT, PRIMARY KEY(name));')
      end
    end
    let(:platform) { { windows: true } }
    let(:sal) { { sal: 'C:\\Users\\me\\AppData\\Local\\Temp\\Gse.~xt' } }

    before do
      lich = Lich
      values = registry_values
      reads = registry_reads
      registry = Module.new
      registry.define_singleton_method(:read_string) do |key, value = '', view: nil|
        reads << [key, value, view]
        values[[key, value]]
      end
      common = Module.new
      common.const_set(:WindowsRegistry, registry)
      lich.const_set(:Common, common)
      shown = dialogs
      lich.define_singleton_method(:msgbox) { |args| shown << args }
      database = db
      lich.define_singleton_method(:db) { database }
      on_windows = platform[:windows]
      lich.define_singleton_method(:windows?) { on_windows }
      stub_const('LICH_VERSION', '5.27.0')
    end

    it 'does nothing, and reads nothing, without a launch file' do
      expect(described_class.notice_if_linked({})).to be(false)

      expect(registry_reads).to be_empty
      expect(logged).to be_empty
      expect(dialogs).to be_empty
    end

    it 'does nothing when neither link is in place' do
      expect(described_class.notice_if_linked(sal)).to be(false)

      expect(registry_reads).to eq([[sge_key, 'RealDirectory', 32], [sal_key, 'RealCommand', 32]])
      expect(logged).to be_empty
      expect(dialogs).to be_empty
    end

    it 'treats an emptied value as unlinked, as Wine unlinking leaves it' do
      registry_values[[sge_key, 'RealDirectory']] = ''
      registry_values[[sal_key, 'RealCommand']] = ''

      expect(described_class.notice_if_linked(sal)).to be(false)
      expect(dialogs).to be_empty
    end

    it 'finds an SGE link, logs the notice and shows it in a warning dialog' do
      registry_values[[sge_key, 'RealDirectory']] = 'C:\\Program Files (x86)\\Simutronics\\Launcher\\'

      expect(described_class.notice_if_linked(sal)).to be(true)

      expect(logged).to eq([described_class.linked_message])
      expect(dialogs).to eq([{ message: described_class.linked_message, icon: :warning }])
    end

    it 'finds a .sal link' do
      registry_values[[sal_key, 'RealCommand']] = '"C:\\Simu\\Launcher.exe" %1'

      expect(described_class.notice_if_linked(sal)).to be(true)
      expect(dialogs.size).to eq(1)
    end

    it 'shows the dialog once per Lich version and keeps logging on every start' do
      registry_values[[sal_key, 'RealCommand']] = '"C:\\Simu\\Launcher.exe" %1'

      3.times { described_class.notice_if_linked(sal) }

      expect(dialogs.size).to eq(1)
      expect(logged.size).to eq(3)
      expect(db.get_first_value("SELECT value FROM lich_settings WHERE name='legacy_link_notice_version';")).to eq('5.27.0')
    end

    it 'shows the dialog again after an update' do
      registry_values[[sal_key, 'RealCommand']] = '"C:\\Simu\\Launcher.exe" %1'
      described_class.notice_if_linked(sal)

      stub_const('LICH_VERSION', '5.28.0')
      described_class.notice_if_linked(sal)

      expect(dialogs.size).to eq(2)
    end

    context 'on a headless start, which no one is there to click through' do
      before { registry_values[[sal_key, 'RealCommand']] = '"C:\\Simu\\Launcher.exe" %1' }

      it 'only logs with --without-frontend, and still shows the dialog on the next normal start' do
        expect(described_class.notice_if_linked(sal, argv: ['--without-frontend', sal[:sal]])).to be(true)

        expect(logged).to eq([described_class.linked_message])
        expect(dialogs).to be_empty

        described_class.notice_if_linked(sal, argv: [sal[:sal]])
        expect(dialogs.size).to eq(1)
      end

      [0, 8000].each do |port|
        it "only logs with a detachable client port (#{port}), as a Saga .sal start has" do
          options = sal.merge(detachable_client_port: port)

          expect(described_class.notice_if_linked(options, argv: ["--detachable-client=#{port}", sal[:sal]])).to be(true)

          expect(logged.size).to eq(1)
          expect(dialogs).to be_empty
          expect(db.get_first_value("SELECT value FROM lich_settings WHERE name='legacy_link_notice_version';")).to be_nil
        end
      end

      it 'only logs with --pipe, whose client waits on stdout, and the next interactive start shows the dialog' do
        expect(described_class.notice_if_linked(sal.merge(pipe: true), argv: ['--pipe', sal[:sal]])).to be(true)

        expect(logged).to eq([described_class.linked_message])
        expect(dialogs).to be_empty
        expect(db.get_first_value("SELECT value FROM lich_settings WHERE name='legacy_link_notice_version';")).to be_nil

        described_class.notice_if_linked(sal, argv: [sal[:sal]])
        expect(dialogs.size).to eq(1)
        expect(db.get_first_value("SELECT value FROM lich_settings WHERE name='legacy_link_notice_version';")).to eq('5.27.0')
      end
    end

    it 'stores the version before the dialog, so a Lich killed while it is up does not block the next start' do
      registry_values[[sal_key, 'RealCommand']] = '"C:\\Simu\\Launcher.exe" %1'
      database = db
      stored_when_shown = []
      Lich.define_singleton_method(:msgbox) do |_args|
        stored_when_shown << database.get_first_value("SELECT value FROM lich_settings WHERE name='legacy_link_notice_version';")
        raise Interrupt # the player kills Lich with the dialog up
      end

      expect { described_class.notice_if_linked(sal, argv: [sal[:sal]]) }.to raise_error(Interrupt)
      expect(stored_when_shown).to eq(['5.27.0'])

      shown = dialogs
      Lich.define_singleton_method(:msgbox) { |args| shown << args }
      described_class.notice_if_linked(sal, argv: [sal[:sal]])
      expect(dialogs).to be_empty
    end

    it 'tells the player to run --uninstall and what happens if they do not' do
      expect(described_class.linked_message).to include('run Lich once with --uninstall', 'moved or deleted', 'https://github.com/elanthia-online/lich-5/issues/2388')
    end

    context 'under Wine' do
      let(:platform) { { windows: false } }
      let(:wine_reads) { [] }

      before do
        reads = wine_reads
        wine = Module.new
        wine.define_singleton_method(:registry_gets) do |key|
          reads << key
          key.end_with?('RealCommand') ? '"C:\\Simu\\Launcher.exe" %1' : false
        end
        stub_const('Wine', wine)
      end

      it 'reads both values from the prefix and finds the link' do
        expect(described_class.notice_if_linked(sal)).to be(true)

        expect(wine_reads).to eq(
          [
            "HKEY_LOCAL_MACHINE\\#{sge_key}\\RealDirectory",
            "HKEY_LOCAL_MACHINE\\#{sal_key}\\RealCommand"
          ]
        )
        expect(registry_reads).to be_empty
      end
    end

    context 'under Wine, where a dialog may not be able to appear' do
      let(:platform) { { windows: false } }

      before do
        wine = Module.new
        wine.define_singleton_method(:registry_gets) do |key|
          key.end_with?('RealCommand') ? '"C:\\Simu\\Launcher.exe" %1' : false
        end
        stub_const('Wine', wine)
        hide_const('Gtk')
      end

      it 'only logs, and stores no version, with no terminal (a launcher start)' do
        allow($stdout).to receive(:isatty).and_return(false)

        expect(described_class.notice_if_linked(sal, argv: ['--no-gtk', sal[:sal]])).to be(true)

        expect(logged).to eq([described_class.linked_message])
        expect(dialogs).to be_empty
        expect(db.get_first_value("SELECT value FROM lich_settings WHERE name='legacy_link_notice_version';")).to be_nil
      end

      it 'prints it on the terminal, not through Lich.msgbox, and stores the version' do
        terminal = StringIO.new
        terminal.define_singleton_method(:isatty) { true }
        original = $stdout
        begin
          $stdout = terminal
          described_class.notice_if_linked(sal, argv: ['--no-gtk', sal[:sal]])
        ensure
          $stdout = original
        end

        expect(terminal.string).to eq("#{described_class.linked_message}\n")
        expect(dialogs).to be_empty
        expect(db.get_first_value("SELECT value FROM lich_settings WHERE name='legacy_link_notice_version';")).to eq('5.27.0')
      end

      it 'does not count a loaded Gtk as a way to show it, since Lich.msgbox has no GTK dialog' do
        allow($stdout).to receive(:isatty).and_return(false)
        stub_const('Gtk', Module.new)

        described_class.notice_if_linked(sal, argv: [sal[:sal]])

        expect(dialogs).to be_empty
        expect(db.get_first_value("SELECT value FROM lich_settings WHERE name='legacy_link_notice_version';")).to be_nil
      end
    end

    context 'on a platform with no registry' do
      let(:platform) { { windows: false } }

      it 'finds no link' do
        hide_const('Wine')

        expect(described_class.notice_if_linked(sal)).to be(false)
        expect(dialogs).to be_empty
      end
    end

    it 'logs and carries on when the check fails' do
      registry_values[[sal_key, 'RealCommand']] = '"C:\\Simu\\Launcher.exe" %1'
      db.execute('DROP TABLE lich_settings;')

      expect { described_class.notice_if_linked(sal) }.not_to raise_error

      expect(logged.last).to start_with('error: could not check for an SGE or .sal link: SQLite3::SQLException')
    end
  end

  describe '.run_unlink_flag' do
    let(:sge_key) { 'Software\\Simutronics\\Launcher' }
    let(:sal_key) { 'Software\\Classes\\Simutronics.Autolaunch\\Shell\\Open\\command' }
    let(:sge_linked) { { 'Directory' => [1, '"C:\\Ruby\\rubyw.exe" "C:\\Lich5\\lich.rbw" '], 'RealDirectory' => [1, 'C:\\Simu\\'] } }
    let(:sal_linked) { { '' => [1, '"C:\\Ruby\\rubyw.exe" "C:\\Lich5\\lich.rbw" %1'], 'RealCommand' => [1, '"C:\\Simu\\Launcher.exe" %1'] } }
    let(:wow32) { {} }
    let(:writable) { true }
    let(:readable) { true }
    let(:journal) { [] }
    let(:elevations) { [] }
    let(:shell_result) { Struct.new(:code, :last_error) { def success? = code > 32 }.new(42, 0) }
    let(:out) { terminal(false) }
    let(:on_windows) { true }

    before do
      lich = Lich
      windows = on_windows
      lich.define_singleton_method(:windows?) { windows }
      stub_const('Win32::Registry', FakeWin32Registry.build(wow32: wow32, journal: journal, writable: writable, readable: readable))
      native = Module.new
      calls = elevations
      result = shell_result
      native.define_singleton_method(:shell_execute) do |**args|
        calls << args
        result
      end
      executable = Module.new
      executable.define_singleton_method(:resolve) { 'C:\\Ruby\\bin\\rubyw.exe' }
      common = Module.new
      common.const_set(:WindowsRegistry, windows_registry)
      common.const_set(:WindowsNative, native)
      common.const_set(:RubyExecutable, executable)
      lich.const_set(:Common, common)
      allow(described_class).to receive(:require_relative)
      allow(described_class).to receive(:pause)
      stub_const('LICH_DIR', 'C:/Lich5')
    end

    around do |example|
      program = $PROGRAM_NAME
      $PROGRAM_NAME = 'C:\\Lich5\\lich.rbw'
      example.run
    ensure
      $PROGRAM_NAME = program
    end

    context 'on Windows, elevated' do
      let(:wow32) { { sge_key => sge_linked, sal_key => sal_linked } }

      it '--uninstall puts back both launcher entries from the 32-bit view, and reports it' do
        expect(described_class.run_unlink_flag('--uninstall', out: out)).to be(true)

        expect(wow32[sge_key]).to eq('Directory' => [1, 'C:\\Simu\\'])
        expect(wow32[sal_key]).to eq('' => [1, '"C:\\Simu\\Launcher.exe" %1'])
        expect(journal.select { |entry| entry.first == :open }.map(&:last).uniq).to eq([0x20019 | 0x20006 | 0x0200])
        expect(out.string).to eq("Uninstall was successful.\n")
        expect(logged).to eq(['Uninstall was successful.'])
        expect(elevations).to be_empty
      end

      it '--unlink-from-sal undoes only the .sal link' do
        expect(described_class.run_unlink_flag('--unlink-from-sal', out: out)).to be(true)

        expect(wow32[sge_key]).to eq(sge_linked)
        expect(out.string).to eq("Successfully unlinked from SAL files.\n")
      end
    end

    context 'on Windows, with nothing linked' do
      let(:wow32) { { sge_key => { 'Directory' => [1, 'C:\\Simu\\'] } } }

      it 'says there was nothing to undo, rather than that it succeeded' do
        expect(described_class.run_unlink_flag('--uninstall', out: out)).to be(true)
        expect(out.string).to eq("Nothing to uninstall: neither SGE nor SAL files were linked to Lich.\n")

        described_class.run_unlink_flag('--unlink-from-sge', out: out)
        expect(out.string.lines.last).to eq("Lich was not linked to SGE; nothing to undo.\n")

        described_class.run_unlink_flag('--unlink-from-sal', out: out)
        expect(out.string.lines.last).to eq("Lich was not linked to SAL files; nothing to undo.\n")
      end
    end

    context 'on Windows, not elevated, with nothing linked and the launcher installed' do
      let(:writable) { false }
      let(:wow32) { { sge_key => { 'Directory' => [1, 'C:\\Simu\\'] }, sal_key => { '' => [1, '"C:\\Simu\\Launcher.exe" %1'] } } }

      it 'reads the saved values, says nothing was linked, and asks for no elevation' do
        expect(described_class.run_unlink_flag('--unlink-from-sge', out: out)).to be(true)
        expect(described_class.run_unlink_flag('--unlink-from-sal', out: out)).to be(true)
        expect(described_class.run_unlink_flag('--uninstall', out: out)).to be(true)

        expect(elevations).to be_empty
        expect(out.string.lines).to eq(
          [
            "Lich was not linked to SGE; nothing to undo.\n",
            "Lich was not linked to SAL files; nothing to undo.\n",
            "Nothing to uninstall: neither SGE nor SAL files were linked to Lich.\n"
          ]
        )
      end
    end

    context 'on Windows, not elevated' do
      let(:writable) { false }
      let(:wow32) { { sge_key => sge_linked, sal_key => sal_linked } }

      # What the elevated copy does once Windows starts it.
      def elevated_copy_unlinks(*keys)
        registry = wow32
        allow(described_class).to receive(:pause) do
          registry[sge_key] = { 'Directory' => [1, 'C:\\Simu\\'] } if keys.include?(:sge)
          registry[sal_key] = { '' => [1, '"C:\\Simu\\Launcher.exe" %1'] } if keys.include?(:sal)
        end
      end

      it 'reruns the flag in an elevated Lich through runas, and reports what the registry then shows' do
        elevated_copy_unlinks(:sge)

        expect(described_class.run_unlink_flag('--unlink-from-sge', out: out)).to be(true)

        expect(elevations).to eq(
          [{ operation: 'runas', file: 'C:\\Ruby\\bin\\rubyw.exe', parameters: '"lich.rbw" --unlink-from-sge --elevated-unlink', directory: 'C:\\Lich5' }]
        )
        expect(out.string).to eq("Successfully unlinked from SGE.\n")
      end

      it 'asks for elevation once for --uninstall, not once per link' do
        elevated_copy_unlinks(:sge, :sal)

        expect(described_class.run_unlink_flag('--uninstall', out: out)).to be(true)

        expect(elevations.map { |call| call[:parameters] }).to eq(['"lich.rbw" --uninstall --elevated-unlink'])
        expect(out.string).to eq("Uninstall was successful.\n")
      end

      context 'when the player declines the elevation prompt' do
        let(:shell_result) { Struct.new(:code, :last_error) { def success? = code > 32 }.new(5, 1223) }

        it 'reports the failure without waiting' do
          expect(described_class.run_unlink_flag('--unlink-from-sge', out: out)).to be(false)

          expect(described_class).not_to have_received(:pause)
          expect(out.string).to eq("Failed to unlink from SGE.\n")
          expect(logged.first).to eq('error: could not start an elevated Lich to run --unlink-from-sge (ShellExecute 5, error 1223)')
        end
      end

      it 'gives up after ELEVATED_WAIT_SECONDS when the link is still there' do
        clock = [0.0]
        allow(described_class).to receive(:now) { clock.first }
        allow(described_class).to receive(:pause) { |seconds| clock[0] += seconds }

        expect(described_class.run_unlink_flag('--unlink-from-sal', out: out)).to be(false)

        expect(clock.first).to eq(described_class::ELEVATED_WAIT_SECONDS)
        expect(out.string).to eq("Failed to unlink from SAL files.\n")
      end

      it 'waits ELEVATED_WAIT_SECONDS in all for --uninstall, not that long for each link' do
        clock = [0.0]
        allow(described_class).to receive(:now) { clock.first }
        allow(described_class).to receive(:pause) { |seconds| clock[0] += seconds }

        expect(described_class.run_unlink_flag('--uninstall', out: out)).to be(false)

        expect(clock.first).to eq(described_class::ELEVATED_WAIT_SECONDS)
        expect(out.string).to eq("Uninstall failed.\n")
      end

      context 'with only SGE linked' do
        let(:wow32) { { sge_key => sge_linked, sal_key => { '' => [1, '"C:\\Simu\\Launcher.exe" %1'] } } }

        it '--uninstall asks for elevation for the SGE link alone and reports success' do
          elevated_copy_unlinks(:sge)

          expect(described_class.run_unlink_flag('--uninstall', out: out)).to be(true)

          expect(elevations.size).to eq(1)
          expect(out.string).to eq("Uninstall was successful.\n")
        end
      end

      context 'as the elevated copy, refused the write even so' do
        it 'fails without starting another copy' do
          expect(described_class.run_unlink_flag('--unlink-from-sge', out: out, argv: %w[--unlink-from-sge --elevated-unlink])).to be(false)

          expect(elevations).to be_empty
          expect(described_class).not_to have_received(:pause)
          expect(out.string).to eq("Failed to unlink from SGE.\n")
          expect(logged.first).to eq("error: the elevated Lich was refused write access to HKEY_LOCAL_MACHINE\\#{sge_key}")
        end

        it 'fails for each refused link with --uninstall, in one copy' do
          expect(described_class.run_unlink_flag('--uninstall', out: out, argv: %w[--uninstall --elevated-unlink])).to be(false)

          expect(elevations).to be_empty
          expect(logged.grep(/refused write access/).size).to eq(2)
          expect(out.string).to eq("Uninstall failed.\n")
        end
      end

      context 'when the saved value cannot even be read' do
        let(:readable) { false }

        it 'still asks for elevation, and reports a failure rather than success when it never reads the value gone' do
          clock = [0.0]
          allow(described_class).to receive(:now) { clock.first }
          allow(described_class).to receive(:pause) { |seconds| clock[0] += seconds }

          expect(described_class.run_unlink_flag('--unlink-from-sge', out: out)).to be(false)

          expect(elevations.size).to eq(1)
          expect(out.string).to eq("Failed to unlink from SGE.\n")
          expect(logged).to include("error: could not read HKEY_LOCAL_MACHINE\\#{sge_key}\\RealDirectory to confirm the unlink")
        end
      end
    end

    context 'under Wine' do
      let(:on_windows) { false }
      let(:wine_values) { { "HKEY_LOCAL_MACHINE\\#{sal_key}\\RealCommand" => '"C:\\Simu\\Launcher.exe" %1' } }
      let(:wine_writes) { [] }
      let(:wine_write_result) { true }

      before do
        values = wine_values
        writes = wine_writes
        ok = wine_write_result
        wine = Module.new
        wine.define_singleton_method(:registry_gets) { |key| values.fetch(key, false) }
        wine.define_singleton_method(:registry_puts) do |key, value|
          writes << [key, value]
          ok
        end
        wine.const_set(:PREFIX, '/home/me/.wine')
        stub_const('Wine', wine)
      end

      it 'puts the saved launcher command back and empties the saved value, in the prefix' do
        expect(described_class.run_unlink_flag('--uninstall', out: out)).to be(true)

        expect(wine_writes).to eq(
          [
            ["HKEY_LOCAL_MACHINE\\#{sal_key}\\", '"C:\\Simu\\Launcher.exe" %1'],
            ["HKEY_LOCAL_MACHINE\\#{sal_key}\\RealCommand", '']
          ]
        )
        expect(out.string).to eq("Uninstall was successful.\n")
      end

      it 'names the prefix it checked when nothing was linked there' do
        described_class.run_unlink_flag('--unlink-from-sge', out: out)

        expect(out.string).to eq("Lich was not linked to SGE in the Wine prefix /home/me/.wine; nothing to undo.\n")
        expect(wine_writes).to be_empty
      end

      context 'when regedit fails' do
        let(:wine_write_result) { false }

        it 'reports the failure' do
          expect(described_class.run_unlink_flag('--unlink-from-sal', out: out)).to be(false)
          expect(out.string).to eq("Failed to unlink from SAL files.\n")
        end
      end
    end

    context 'on a platform with no registry' do
      let(:on_windows) { false }

      it 'says there was nothing to undo' do
        hide_const('Wine')

        expect(described_class.run_unlink_flag('--uninstall', out: out)).to be(true)
        expect(out.string).to eq("Nothing to uninstall: neither SGE nor SAL files were linked to Lich.\n")
      end
    end
  end
end
