# frozen_string_literal: true

require_relative '../../spec_helper'

RSpec.describe 'Lich::Common::ScriptDebugLog' do
  before(:context) do
    # Required explicitly: Script's buffers need it, and relying on another spec
    # file to have loaded it first makes this file order-dependent.
    require_relative '../../../lib/common/limitedarray'
    require_relative '../../../lib/common/script'
  end

  after(:context) do
    Lich::Common::ScriptDebugLog.close_all if Lich::Common.const_defined?(:ScriptDebugLog, false)
    %i[SubScript ExecScript WizardScript Script Scripting TRUSTED_SCRIPT_BINDING].each do |const_name|
      Lich::Common.send(:remove_const, const_name) if Lich::Common.const_defined?(const_name, false)
    end
    $LOADED_FEATURES.delete_if { |path| path.end_with?('/lib/common/script.rb') }
    # ScriptDebugLog is deliberately left loaded: its ScriptDeath handler is
    # registered at load time, and unloading it would leave that handler holding
    # a removed constant for every later spec that triggers script death.
  end

  let(:described_class) { Lich::Common::ScriptDebugLog }
  let(:log_root) { Dir.mktmpdir('lich-debug-log-spec') }

  # A Script with just enough state for the debug log to use: allocate avoids
  # reading a script file off disk or publishing to the running registry.
  def build_script(name, args = [])
    Lich::Common::Script.allocate.tap do |instance|
      instance.instance_variable_set(:@name, name)
      instance.instance_variable_set(:@vars, args)
      instance.instance_variable_set(:@downstream_buffer, Lich::Common::LimitedArray.new)
      instance.instance_variable_set(:@upstream_buffer, Lich::Common::LimitedArray.new)
      instance.instance_variable_set(:@want_downstream, false)
      instance.instance_variable_set(:@want_downstream_xml, false)
      instance.instance_variable_set(:@want_upstream, false)
      instance.instance_variable_set(:@want_script_output, false)
      instance.instance_variable_set(:@watchfor, {})
      allow(instance).to receive(:echo)
    end
  end

  # game/name come from the spec_helper XMLData mock ("rspec" / "testing").
  def script_dir(script_name)
    File.join(log_root, 'debug', 'rspec-testing', script_name)
  end

  # Stream channels are batched, so force them to disk before asserting.
  def contents_of(script)
    Lich::Common::ScriptDebugLog.for(script)&.flush
    File.read(script.debug_log_path)
  end

  before do
    stub_const('LOG_DIR', log_root)
  end

  after do
    described_class.close_all
    described_class.retained_files = nil
    described_class.lines_per_file = nil
    FileUtils.remove_entry(log_root) if File.directory?(log_root)
  end

  describe 'enabling and disabling' do
    it 'reports inactive until a script opens a log' do
      expect(described_class.active?).to be false
    end

    it 'creates a timestamped file in the per-character, per-script directory' do
      script = build_script('bigshot')

      script.debug_log = true

      expect(File.dirname(script.debug_log_path)).to eq(script_dir('bigshot'))
      expect(File.basename(script.debug_log_path)).to match(/\A\d{8}-\d{6}-\d{3}\.log\z/)
      expect(File.exist?(script.debug_log_path)).to be true
    end

    it 'reports active and answers debug_log? once open' do
      script = build_script('bigshot')

      script.debug_log = true

      expect(described_class.active?).to be true
      expect(script.debug_log?).to be true
    end

    it 'returns no path while logging is off' do
      script = build_script('bigshot')

      expect(script.debug_log_path).to be_nil
      expect(script.debug_log?).to be false
    end

    it 'writes a run header naming the script and character' do
      script = build_script('bigshot', ['debug file'])

      script.debug_log = true

      expect(contents_of(script)).to include('debug log opened')
      expect(contents_of(script)).to include('script: bigshot')
      expect(contents_of(script)).to include('character: testing')
      expect(contents_of(script)).to include('args: debug file')
    end

    it 'is idempotent when enabled twice, keeping the same file' do
      script = build_script('bigshot')

      script.debug_log = true
      first_path = script.debug_log_path
      script.debug_log = true

      expect(script.debug_log_path).to eq(first_path)
      expect(Dir.children(script_dir('bigshot')).length).to eq(1)
    end

    it 'closes and flushes on disable, and goes inactive' do
      script = build_script('bigshot')
      script.debug_log = true
      path = script.debug_log_path

      script.debug_log = false

      expect(script.debug_log?).to be false
      expect(described_class.active?).to be false
      expect(File.read(path)).to include('debug log closed')
    end

    it 'tolerates disable when logging was never enabled' do
      script = build_script('bigshot')

      expect { script.debug_log = false }.not_to raise_error
      expect(script.debug_log?).to be false
    end

    it 'creates a distinct file when reopened within the same wall-clock second' do
      frozen = Time.now
      allow(Time).to receive(:now).and_return(frozen)
      script = build_script('bigshot')

      script.debug_log = true
      first_path = script.debug_log_path
      script.debug_log = false

      script.debug_log = true
      second_path = script.debug_log_path

      expect(second_path).not_to eq(first_path)
      expect(File.read(first_path)).to include('debug log closed')
      expect(File.read(second_path)).to include('debug log opened')
      expect(File.read(second_path)).not_to include('debug log closed')
    end
  end

  describe 'channel capture' do
    it 'records raw downstream XML through the Script fan-out' do
      script = build_script('bigshot')
      script.debug_log = true

      Lich::Common::Script.new_downstream_xml("<pushBold/>a kobold<popBold/>\r\n")

      expect(contents_of(script)).to match(/XML \s+<pushBold\/>a kobold<popBold\/>/)
    end

    it 'does not log stripped downstream lines, which the XML channel already carries' do
      script = build_script('bigshot')
      script.debug_log = true

      Lich::Common::Script.new_downstream('You see a kobold.')

      expect(contents_of(script)).not_to include('You see a kobold.')
    end

    it 'records client input typed while the script runs' do
      script = build_script('bigshot')
      script.debug_log = true

      Lich::Common::Script.new_upstream('attack kobold')

      expect(contents_of(script)).to match(/YOU \s+attack kobold/)
    end

    it 'records script output, which carries script-issued commands' do
      script = build_script('bigshot')
      script.debug_log = true

      Lich::Common::Script.new_script_output('[bigshot]>attack kobold')

      expect(contents_of(script)).to match(/OUT \s+\[bigshot\]>attack kobold/)
    end

    it 'stamps every entry with a millisecond timestamp' do
      script = build_script('bigshot')
      script.debug_log = true

      Lich::Common::Script.new_downstream_xml('You see a kobold.')

      expect(contents_of(script)).to match(/^\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}\] /)
    end

    it 'keeps the log open and writes the bytes when debug_msg gets invalid UTF-8' do
      script = build_script('bigshot')
      script.debug_log = true
      bad = "read #{0xE9.chr}t".dup.force_encoding(Encoding::UTF_8) # cp1252 bytes, tagged UTF-8

      script.debug_msg(bad)

      expect(script.debug_log?).to be true
      expect(File.binread(script.debug_log_path)).to include("MSG  read #{0xE9.chr}t".b)
    end

    # Defensive: Lich's own regexps raise on such a line before the fan-out
    # today (do_client, respond), so this guards the broadcast path only.
    it 'keeps every open log open and writes the bytes when a broadcast line is not valid UTF-8' do
      first = build_script('bigshot')
      second = build_script('eloot')
      first.debug_log = true
      second.debug_log = true
      e_acute = [0xE9].pack('U') # valid UTF-8
      latin1_e = 0xE9.chr # one byte, not valid UTF-8
      bad = "go #{latin1_e}ast".dup.force_encoding(Encoding::UTF_8)

      Lich::Common::Script.new_upstream(bad)
      Lich::Common::Script.new_script_output("caf#{e_acute} ready")

      [first, second].each do |script|
        expect(script.debug_log?).to be true
        bytes = File.binread(script.tap { |s| described_class.for(s).flush }.debug_log_path)
        expect(bytes).to include("YOU  go #{latin1_e}ast".b)
        expect(bytes).to include("OUT  caf#{e_acute} ready".b)
      end
    end

    it 'drops the <c> prefix GSL front ends put on typed commands' do
      script = build_script('bigshot')
      script.debug_log = true

      Lich::Common::Script.new_upstream('<c>attack kobold')

      expect(contents_of(script)).to match(/YOU  attack kobold$/)
    end

    it 'stamps and tags each line of a multi-line message' do
      script = build_script('bigshot')
      script.debug_log = true

      script.debug_msg("state dump:\nhp: 100\nmana: 50")

      lines = contents_of(script).lines.grep(/state dump|hp: 100|mana: 50/)
      expect(lines.length).to eq(3)
      expect(lines).to all(match(/\A\[\d{4}-\d{2}-\d{2} [\d:.]+\] MSG  /))
    end

    it 'puts a burst on disk at the game prompt without waiting for a later line' do
      script = build_script('bigshot')
      script.debug_log = true
      path = script.debug_log_path

      Lich::Common::Script.new_downstream_xml('You swing at a kobold.')
      Lich::Common::Script.new_downstream_xml('<prompt time="1">&gt;</prompt>')

      expect(File.read(path)).to include('You swing at a kobold.')
    end

    it 'ignores blank and nil payloads' do
      script = build_script('bigshot')
      script.debug_log = true
      before_lines = contents_of(script).lines.length

      described_class.broadcast(:downstream_xml, nil)
      described_class.broadcast(:downstream_xml, '')
      described_class.broadcast(:downstream_xml, "\r\n")

      expect(contents_of(script).lines.length).to eq(before_lines)
    end
  end

  describe 'fan-out when no log is open' do
    it 'leaves the existing downstream fan-out behaviour untouched' do
      script = build_script('bigshot')
      script.want_downstream = true
      allow(Lich::Common::Script).to receive(:__running_snapshot).and_return([script])

      Lich::Common::Script.new_downstream('You see a kobold.')

      expect(script.downstream_buffer.to_a).to eq(['You see a kobold.'])
      expect(described_class.active?).to be false
    end

    it 'does not create any log directory' do
      Lich::Common::Script.new_downstream_xml('<prompt/>')
      Lich::Common::Script.new_upstream('north')

      expect(File.directory?(File.join(log_root, 'debug'))).to be false
    end
  end

  describe 'debug_msg' do
    it 'writes to the file when logging is on' do
      script = build_script('bigshot')
      script.debug_log = true

      script.debug_msg('initialize | options: {}')

      expect(contents_of(script)).to match(/MSG \s+initialize \| options: \{\}/)
      expect(script).not_to have_received(:echo)
    end

    it 'echoes to screen when logging is off' do
      script = build_script('bigshot')

      script.debug_msg('initialize | options: {}')

      expect(script).to have_received(:echo).with('initialize | options: {}')
    end

    it 'drops the message when to_screen is false and no log is open' do
      script = build_script('eloot')

      script.debug_msg('handled by the script itself', to_screen: false)

      expect(script).not_to have_received(:echo)
    end

    it 'still writes to the file when to_screen is false and a log is open' do
      script = build_script('eloot')
      script.debug_log = true

      script.debug_msg('handled by the script itself', to_screen: false)

      expect(contents_of(script)).to include('handled by the script itself')
      expect(script).not_to have_received(:echo)
    end

    it 'reports the destination directory even while logging is off' do
      script = build_script('bigshot')

      expect(script.debug_log_dir).to eq(script_dir('bigshot'))
      expect(script.debug_log_path).to be_nil
    end

    it 'reports a directory that matches where an opened log lands' do
      script = build_script('bigshot')
      directory = script.debug_log_dir

      script.debug_log = true

      expect(File.dirname(script.debug_log_path)).to eq(directory)
    end

    it 'flushes immediately so the message is readable without closing' do
      script = build_script('bigshot')
      script.debug_log = true

      script.debug_msg('checkpoint reached')

      expect(File.read(script.debug_log_path)).to include('checkpoint reached')
    end
  end

  describe 'multiple scripts logging at once' do
    it 'gives each script its own file with no shared hook names to collide' do
      bigshot = build_script('bigshot')
      eloot = build_script('eloot')

      bigshot.debug_log = true
      eloot.debug_log = true
      Lich::Common::Script.new_downstream_xml('You see a kobold.')

      expect(bigshot.debug_log_path).not_to eq(eloot.debug_log_path)
      expect(contents_of(bigshot)).to include('You see a kobold.')
      expect(contents_of(eloot)).to include('You see a kobold.')
    end

    it 'keeps the survivor logging when the other script closes' do
      bigshot = build_script('bigshot')
      eloot = build_script('eloot')
      bigshot.debug_log = true
      eloot.debug_log = true

      eloot.debug_log = false
      Lich::Common::Script.new_downstream_xml('You see a rolton.')

      expect(bigshot.debug_log?).to be true
      expect(contents_of(bigshot)).to include('You see a rolton.')
      expect(described_class.active?).to be true
    end
  end

  describe 'teardown on script death' do
    it 'closes the log from the ScriptDeath handler' do
      script = build_script('bigshot')
      script.debug_log = true
      path = script.debug_log_path

      Lich::Common::ScriptDeath.run(script)

      expect(script.debug_log?).to be false
      expect(described_class.active?).to be false
      expect(File.read(path)).to include('debug log closed')
    end

    it 'captures anything logged before death, since handlers run after at_exit' do
      script = build_script('bigshot')
      script.debug_log = true
      path = script.debug_log_path

      script.debug_msg('before_dying ran')
      Lich::Common::ScriptDeath.run(script)

      expect(File.read(path)).to include('before_dying ran')
    end
  end

  describe 'retention' do
    it 'prunes old runs down to the retained-file limit' do
      allow(described_class).to receive(:retained_files).and_return(3)
      directory = script_dir('bigshot')
      FileUtils.mkdir_p(directory)
      %w[20200101-000001-000.log 20200101-000002-000.log 20200101-000003-000.log 20200101-000004-000.log].each do |name|
        File.write(File.join(directory, name), 'old')
      end

      build_script('bigshot').debug_log = true

      expect(Dir.children(directory).length).to eq(3)
    end

    it 'keeps the newest runs and deletes the oldest' do
      allow(described_class).to receive(:retained_files).and_return(2)
      directory = script_dir('bigshot')
      FileUtils.mkdir_p(directory)
      %w[20200101-000001-000.log 20200101-000009-000.log].each do |name|
        File.write(File.join(directory, name), 'old')
      end

      build_script('bigshot').debug_log = true

      expect(Dir.children(directory)).to include('20200101-000009-000.log')
      expect(Dir.children(directory)).not_to include('20200101-000001-000.log')
    end

    it 'defaults to DEFAULT_RETAINED_FILES' do
      expect(described_class.retained_files).to eq(Lich::Common::ScriptDebugLog::DEFAULT_RETAINED_FILES)
    end

    it 'honours a process-wide override' do
      described_class.retained_files = 5

      expect(described_class.retained_files).to eq(5)
    end

    it 'falls back to the default for a nonsense override' do
      described_class.retained_files = 0

      expect(described_class.retained_files).to eq(Lich::Common::ScriptDebugLog::DEFAULT_RETAINED_FILES)
    end

    it 'does not consult Lich debug log retention, which governs Lich internals' do
      expect(Lich).not_to receive(:max_debug_logs)

      build_script('bigshot').debug_log = true

      expect(described_class.retained_files).to eq(Lich::Common::ScriptDebugLog::DEFAULT_RETAINED_FILES)
    end

    it 'prunes same-second collision filenames alongside each other' do
      allow(described_class).to receive(:retained_files).and_return(2)
      directory = script_dir('bigshot')
      FileUtils.mkdir_p(directory)
      %w[20200101-000001-000.log 20200101-000001-001.log].each do |name|
        File.write(File.join(directory, name), 'old')
      end

      build_script('bigshot').debug_log = true

      expect(Dir.children(directory).length).to eq(2)
    end

    it 'numbers a same-second run above the runs pruning kept, so it sorts newest' do
      allow(described_class).to receive(:retained_files).and_return(2)
      allow(Time).to receive(:now).and_return(Time.new(2026, 8, 4, 18, 25, 0))
      script = build_script('bigshot')
      paths = Array.new(3) do
        script.debug_log = true
        path = script.debug_log_path
        script.debug_log = false
        path
      end

      remaining = Dir.children(script_dir('bigshot')).sort
      expect(remaining).to eq([File.basename(paths[1]), File.basename(paths[2])])
      expect(File.basename(paths[2])).to eq('20260804-182500-002.log')
    end

    it 'never prunes a file another instance of the script is still writing' do
      allow(described_class).to receive(:retained_files).and_return(1)
      first = build_script('bigshot')
      first.debug_log = true
      first_path = first.debug_log_path

      second = build_script('bigshot')
      second.debug_log = true
      first.debug_msg('first still writing')

      expect(second.debug_log_path).not_to eq(first_path)
      expect(File.read(first_path)).to include('first still writing')
    end

    it 'leaves unrelated files in the directory alone' do
      allow(described_class).to receive(:retained_files).and_return(1)
      directory = script_dir('bigshot')
      FileUtils.mkdir_p(directory)
      File.write(File.join(directory, 'notes.txt'), 'keep me')

      build_script('bigshot').debug_log = true

      expect(Dir.children(directory)).to include('notes.txt')
    end
  end

  describe 'rolling over to a new file' do
    def files_in(script_name)
      Dir.children(script_dir(script_name)).sort.map { |name| File.join(script_dir(script_name), name) }
    end

    it 'moves on to a new file every lines_per_file lines, each naming the other, losing no line' do
      described_class.lines_per_file = 5
      script = build_script('bigshot')
      script.debug_log = true
      first_path = script.debug_log_path

      12.times { |i| script.debug_msg("entry #{i}") }
      script.debug_log = false

      files = files_in('bigshot')
      expect(files.length).to eq(3)
      expect(files.first).to eq(first_path)
      expect(File.readlines(files[0]).last).to include("debug log continued in #{File.basename(files[1])}")
      expect(File.readlines(files[1]).first).to include("debug log continued from #{File.basename(files[0])} (script: bigshot | part 2)")
      entries = files.flat_map { |f| File.readlines(f) }.grep(/MSG  entry \d+$/).map { |l| l[/entry \d+/] }
      expect(entries).to eq(Array.new(12) { |i| "entry #{i}" })
      expect(File.readlines(files.last).last).to include('debug log closed')
    end

    it 'counts each line of a multi-line entry toward the limit' do
      described_class.lines_per_file = 4
      script = build_script('bigshot')
      script.debug_log = true # the header is line 1

      script.debug_msg("a\nb\nc") # lines 2-4: this file is full
      script.debug_msg('d')

      expect(files_in('bigshot').length).to eq(2)
      expect(File.read(files_in('bigshot').last)).to include('MSG  d')
    end

    it 'keeps debug_log_path on the file being written' do
      described_class.lines_per_file = 3
      script = build_script('bigshot')
      script.debug_log = true

      5.times { |i| script.debug_msg("entry #{i}") }

      expect(script.debug_log_path).to eq(files_in('bigshot').last)
      script.debug_msg('latest')
      expect(File.read(script.debug_log_path)).to include('latest')
    end

    it 'prunes to retained_files as it rolls over, never the file being written' do
      described_class.lines_per_file = 3
      described_class.retained_files = 2
      script = build_script('bigshot')
      script.debug_log = true

      20.times { |i| script.debug_msg("entry #{i}") }

      files = files_in('bigshot')
      expect(files.length).to eq(2)
      expect(files.last).to eq(script.debug_log_path)
      expect(File.read(files.last)).to include('entry 19')
    end

    it 'defaults to DEFAULT_LINES_PER_FILE and falls back to it for nonsense' do
      expect(described_class.lines_per_file).to eq(100_000)
      described_class.lines_per_file = 0
      expect(described_class.lines_per_file).to eq(Lich::Common::ScriptDebugLog::DEFAULT_LINES_PER_FILE)
    end
  end

  describe 'path safety' do
    it 'flattens path separators in custom script names into one segment' do
      script = build_script('custom/mytest')

      script.debug_log = true

      expect(File.dirname(script.debug_log_path)).to eq(script_dir('custom_mytest'))
    end
  end

  describe 'write failures' do
    it 'closes the log and reports instead of raising into the game stream' do
      allow(described_class).to receive(:__report)
      script = build_script('bigshot')
      script.debug_log = true
      writer = described_class.for(script)
      writer.instance_variable_get(:@io).close

      expect { Lich::Common::Script.new_downstream_xml('You see a kobold.') }.not_to raise_error
      expect(writer.open?).to be false
    end

    it 'reports the log as closed and falls back to echo, even though the writer stays registered' do
      allow(described_class).to receive(:__report)
      script = build_script('bigshot')
      script.debug_log = true
      described_class.for(script).instance_variable_get(:@io).close
      Lich::Common::Script.new_downstream_xml('You see a kobold.') # trips __disable

      expect(script.debug_log?).to be false
      expect(script.debug_log_path).to be_nil

      expect(script).to receive(:echo).with('still here')
      script.debug_msg('still here')
    end

    it 'opens a new file when re-enabled after a write failure closed the log' do
      allow(described_class).to receive(:__report)
      script = build_script('bigshot')
      script.debug_log = true
      described_class.for(script).instance_variable_get(:@io).close
      Lich::Common::Script.new_downstream_xml('You see a kobold.') # trips __disable

      script.debug_log = true

      expect(script.debug_log?).to be true
      script.debug_msg('back again')
      expect(File.read(script.debug_log_path)).to include('back again')
    end
  end
end
