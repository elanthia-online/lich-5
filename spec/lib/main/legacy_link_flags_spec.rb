# frozen_string_literal: true

require 'rspec'
require 'stringio'
require 'sqlite3'
require_relative '../../../lib/main/legacy_link_flags'
# Loaded now so the require in read_link_value is a no-op and the stand-in
# below is what answers.
require_relative '../../../lib/common/windows_registry'

RSpec.describe Lich::Main::LegacyLinkFlags do
  let(:flags) { %w[--link-to-sge --unlink-from-sge --link-to-sal --unlink-from-sal --install --uninstall] }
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

  describe '.deprecated?' do
    it 'matches each of the six link flags exactly' do
      expect(flags.map { |flag| described_class.deprecated?(flag) }).to all(be(true))
    end

    it 'does not match other arguments, other spellings, or values' do
      %w[--link-to-sge=1 --LINK-TO-SGE --install-dir --sal --linked -g --unlink].each do |arg|
        expect(described_class.deprecated?(arg)).to be(false), arg
      end
    end
  end

  describe '.deprecation_message' do
    it 'names the flag, says it will be removed, offers what replaces it and links the issue' do
      message = described_class.deprecation_message('--link-to-sal')

      expect(message).to start_with('warning: --link-to-sal is deprecated and will be removed')
      expect(message).to include('Lich login window', 'Saga', 'https://github.com/elanthia-online/lich-5/issues/2388')
    end

    it 'tells a user who linked Lich earlier how to undo it while the flags still exist' do
      expect(described_class.deprecation_message('--link-to-sge')).to include('run Lich once with --uninstall')
    end
  end

  describe '.warn_if_deprecated' do
    it 'logs the warning and prints it to a terminal' do
      out = terminal(true)

      expect(described_class.warn_if_deprecated('--install', out: out)).to be(true)

      expect(logged).to eq([described_class.deprecation_message('--install')])
      expect(out.string).to eq("#{described_class.deprecation_message('--install')}\n")
    end

    it 'only logs when stdout is not a terminal (rubyw, a shortcut)' do
      out = terminal(false)

      described_class.warn_if_deprecated('--uninstall', out: out)

      expect(logged).to eq([described_class.deprecation_message('--uninstall')])
      expect(out.string).to be_empty
    end

    it 'writes nothing for any other argument' do
      out = terminal(true)

      expect(described_class.warn_if_deprecated('--reconnect', out: out)).to be(false)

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
end
