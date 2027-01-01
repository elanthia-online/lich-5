# frozen_string_literal: true

require 'open3'
require 'rbconfig'
require_relative '../spec_helper'

# Characterization tests for do_client's ;command dispatch chain.
#
# These pin CURRENT behavior, bugs included, so that a later refactor of the
# chain can be checked against them. They deliberately assert on the exact
# strings and call arguments the chain produces today rather than on what it
# arguably ought to produce; where a test pins something that looks wrong, it
# says so.
#
# do_client cannot be exercised in-process: requiring global_defs.rb
# redefines respond/get/put and the rest of the script-facing DSL against
# production game infrastructure, which breaks every example that runs after
# it (see the note at the top of spec/lib/global_defs_spec.rb). So each
# example runs a probe in a child process, the same technique
# global_defs_spec.rb uses for its own do_client tests.
#
# The chain is an ordered if/elsif: the FIRST matching branch wins and the
# final else treats anything unmatched as a script name. Order is therefore
# load-bearing in several places, and the "ordering" section below pins the
# overlaps that matter.

# The six uniform display toggles, as {word => [accessor, message]}. They all
# share one shape -- read the current value, negate it, let an explicit
# true/false argument override, report, write back -- which makes them the
# clearest candidate for collapsing into a table, so each is pinned here with
# its exact message and accessor. Defined at file scope rather than inside the
# example group so before(:context) can reach it.
UNIFORM_DISPLAY_TOGGLES = {
  'lichid'       => ['display_lichid',      'Changing Lich to display Lich ID#s to'],
  'uid'          => ['display_uid',         'Changing Lich to display RealID#s to'],
  'exits'        => ['display_exits',       'Changing Lich to display Room Exits of non-StringProc/Obvious exits to'],
  'stringprocs'  => ['display_stringprocs', 'Changing Lich to display Room Exits of StringProcs to'],
  'roomlinks'    => ['display_room_links',  'Changing Lich to display room exits as clickable command links to'],
  'roommono'     => ['display_room_mono',   'Changing Lich to display room information in monospace font to'],
  'scriptwindow' => ['display_script_window', 'Changing Lich to display the Lich Scripts window to']
}.freeze

# Runs do_client probes in a child process, never in the RSpec process.
#
# Starting Ruby and loading spec_helper and global_defs.rb costs about 100ms,
# and this file runs about 50 probes. Where fork is available, one server
# process loads them once and forks a fresh copy of itself for each probe.
# Every probe therefore still starts from the same untouched state, and
# nothing a probe defines reaches the next one. Windows has no fork, so it
# falls back to one new Ruby process per probe.
module DoClientProbe
  ROOT = File.expand_path('../..', __dir__)
  PRELOAD = <<~PRELOAD
    require './spec/spec_helper'
    require 'common/detachable_client_registry'
    require './lib/global_defs'
  PRELOAD

  # Reads one probe source at a time from the parent. For each, a forked
  # child sends its stdout/stderr to temp files and evaluates the source as
  # `ruby -e` would. An uncaught error prints and exits 1, and at_exit
  # hooks run. The server then returns [stdout, stderr, success].
  SERVER = <<~SERVER
    #{PRELOAD}
    require 'tempfile'
    requests = $stdin.dup.binmode
    replies = $stdout.dup.binmode
    loop do
      source = begin
        Marshal.load(requests)
      rescue EOFError
        break
      end
      out = Tempfile.new('do-client-probe-out')
      err = Tempfile.new('do-client-probe-err')
      pid = fork do
        requests.close
        replies.close
        # fd 0 is still the request pipe; give the probe an empty stdin,
        # as Open3.capture3 did, so a probe that reads it cannot deadlock.
        $stdin.reopen(File::NULL)
        $stdout.reopen(out.path, 'w')
        $stderr.reopen(err.path, 'w')
        TOPLEVEL_BINDING.eval(source, '-e')
      end
      Process.wait(pid)
      Marshal.dump([File.read(out.path), File.read(err.path), $?.success?], replies)
      replies.flush
      out.close!
      err.close!
    end
  SERVER

  def self.run(source)
    return run_in_new_process(source) unless Process.respond_to?(:fork)

    @server ||= IO.popen([RbConfig.ruby, "-I#{File.join(ROOT, 'lib')}", '-e', SERVER], 'r+b', chdir: ROOT)
    begin
      Marshal.dump(source, @server)
      @server.flush
      Marshal.load(@server)
    rescue EOFError, Errno::EPIPE
      stop
      raise 'do_client probe server exited before replying (did the spec_helper/global_defs ' \
            'preload fail?). Its error is on stderr earlier in this run.'
    end
  end

  def self.run_in_new_process(source)
    out, err, status = Open3.capture3(RbConfig.ruby, "-I#{File.join(ROOT, 'lib')}", '-e', PRELOAD + source, chdir: ROOT)
    [out, err, status.success?]
  end

  def self.stop
    return unless @server

    @server.close
    @server = nil
  end
end

RSpec.describe 'do_client command dispatch' do
  # Runs +probe+ after loading global_defs.rb with the game infrastructure
  # stubbed. +game+ sets what XMLData.game reports, which gates 16 of the
  # chain's branches.
  def probe(body, game: 'GSIV')
    source = <<~PROBE
      $lich_char_regex = /;/
      $clean_lich_char = ';'
      $cmd_prefix = '<c>'
      $_CLIENTBUFFER_ = []
      Object.const_set(:LICH_VERSION, 'test') unless Object.const_defined?(:LICH_VERSION)
      Lich.const_set(:MAX_DEBUG_LOGS_DEFAULT, 10) unless Lich.const_defined?(:MAX_DEBUG_LOGS_DEFAULT)
      XMLData.define_singleton_method(:game) { #{game.inspect} }
      UpstreamHook.define_singleton_method(:run) { |line| line }
      Object.send(:define_method, :respond) { |message = nil| puts("R:\#{message}") }
      Object.send(:define_method, :new_upstream) { |_line| nil }
      Script.define_singleton_method(:new_upstream) { |_line| nil }

      #{body}
    PROBE
    out, err, ok = DoClientProbe.run(source)
    raise "probe failed:\n#{err}" unless ok

    out
  end

  after(:context) { DoClientProbe.stop }

  # Most branches only need to know that a named script was looked up. This
  # builds a fake script whose every interesting method announces itself.
  def fake_script_helper
    <<~RUBY
      # children: scripts this one pauses and unpauses with itself, the way
      # Script#pause passes a pause on to child scripts.
      def fake_script(name, paused: false, no_pause_all: false, paused_by_parent: false, children: [])
        state = { paused: paused }
        s = Object.new
        s.define_singleton_method(:name) { name }
        s.define_singleton_method(:paused?) { state[:paused] }
        s.define_singleton_method(:paused_by_parent?) { paused_by_parent }
        s.define_singleton_method(:no_pause_all) { no_pause_all }
        s.define_singleton_method(:kill) { puts "KILL \#{name}" }
        # What a player's ;kill marks on the script before killing it (#2657).
        s.define_singleton_method(:killed_externally=) { |value| puts "MARK \#{name} \#{value.inspect}" }
        s.define_singleton_method(:kill_source=) { |value| puts "SOURCE \#{name} \#{value.inspect}" }
        s.define_singleton_method(:pause) do
          puts "PAUSE \#{name}"
          state[:paused] = true
          children.each { |child| child.pause unless child.paused? }
        end
        s.define_singleton_method(:unpause) do
          puts "UNPAUSE \#{name}"
          state[:paused] = false
          children.each { |child| child.unpause if child.paused? }
        end
        s.define_singleton_method(:want_downstream) { true }
        s.define_singleton_method(:downstream_buffer) { @buf ||= [] }
        s.define_singleton_method(:unique_buffer) { @ubuf ||= [] }
        s
      end
    RUBY
  end

  describe 'script control' do
    it 'kills the most recent script for ;k, ;kill and ;stop' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) { [fake_script('first'), fake_script('last')] }
        %w[k kill stop].each { |c| do_client(";\#{c}") }
      RUBY
      expect(out.scan(/KILL last/).length).to eq(3)
    end

    # walk_to reads the mark to tell the player's ;kill go2 from go2 ending by
    # itself (#2657); the source names the command in the exit message.
    it 'marks the script killed by the player, before killing it, for ;k, ;kill and ;stop' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        $clean_lich_char = ';'
        Script.define_singleton_method(:running) { [fake_script('first'), fake_script('last')] }
        %w[k kill stop].each { |c| do_client(";\#{c}") }
      RUBY
      lines = out.lines.map(&:chomp).grep(/\A(MARK|SOURCE|KILL) /)
      expected = [
        'MARK last true', 'SOURCE last [";k"]', 'KILL last',
        'MARK last true', 'SOURCE last [";kill"]', 'KILL last',
        'MARK last true', 'SOURCE last [";stop"]', 'KILL last'
      ]
      expect(lines).to eq(expected)
    end

    it 'reports when there is nothing to kill' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:running) { [] }
        do_client(';k')
      RUBY
      expect(out).to include('R:--- Lich: no scripts to kill')
    end

    it 'pauses the most recent unpaused script and unpauses the most recent paused one' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) { [fake_script('a'), fake_script('b', paused: true)] }
        do_client(';p')
        do_client(';u')
      RUBY
      expect(out).to include('PAUSE a')
      expect(out).to include('UNPAUSE b')
    end

    it 'unpauses a paused parent rather than the child it is holding for ;u' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) do
          [fake_script('parent', paused: true), fake_script('child', paused: true, paused_by_parent: true)]
        end
        do_client(';u')
      RUBY
      expect(out).to include('UNPAUSE parent')
      expect(out).not_to include('UNPAUSE child')
    end

    it 'falls back to a held child for ;u when no other script is paused' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) { [fake_script('child', paused: true, paused_by_parent: true)] }
        do_client(';u')
      RUBY
      expect(out).to include('UNPAUSE child')
    end

    it 'pauses and unpauses a child once for ;pa and ;ua when its parent passes the pause on' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        child = fake_script('child')
        running = [fake_script('parent', children: [child]), child]
        Script.define_singleton_method(:running) { running }
        do_client(';pa')
        do_client(';ua')
      RUBY
      expect(out.scan(/^PAUSE child$/).length).to eq(1)
      expect(out.scan(/^UNPAUSE child$/).length).to eq(1)
    end

    it 'reports when there is nothing to pause or unpause' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) { [fake_script('a', paused: true)] }
        do_client(';p')
        Script.define_singleton_method(:running) { [fake_script('a')] }
        do_client(';u')
      RUBY
      expect(out).to include('R:--- Lich: no scripts to pause')
      expect(out).to include('R:--- Lich: no scripts to unpause')
    end

    it 'routes ;ka, ;kill all and ;stop all through Script.kill_all' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:kill_all) { |force: false, context: :runtime| puts "KA force=\#{force}"; 1 }
        ['ka', 'kill all', 'killall', 'stop all'].each { |c| do_client(";\#{c}") }
      RUBY
      expect(out.scan(/KA force=false/).length).to eq(4)
    end

    it 'routes ;kd through forced teardown' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:kill_all) { |force: false, context: :runtime| puts "KA force=\#{force}"; 1 }
        do_client(';kd')
      RUBY
      expect(out).to include('KA force=true')
    end

    it 'skips no_pause_all scripts for ;pa and ;ua' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) { [fake_script('normal'), fake_script('protected', no_pause_all: true)] }
        do_client(';pa')
      RUBY
      expect(out).to include('PAUSE normal')
      expect(out).not_to include('PAUSE protected')
    end

    it 'targets a named script for ;kill/;pause/;unpause <name>' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) { [fake_script('alpha')] }
        Script.define_singleton_method(:hidden) { [] }
        do_client(';kill alpha')
        do_client(';pause alpha')
        do_client(';unpause alpha')
      RUBY
      expect(out).to include('KILL alpha')
      expect(out).to include('PAUSE alpha')
      expect(out).to include('UNPAUSE alpha')
    end

    it 'marks a named script killed by the player, before killing it, and only for ;kill' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        $clean_lich_char = ';'
        Script.define_singleton_method(:running) { [fake_script('alpha')] }
        Script.define_singleton_method(:hidden) { [fake_script('ghost')] }
        do_client(';pause alpha')
        do_client(';unpause alpha')
        do_client(';kill alpha')
        do_client(';stop ghost')
      RUBY
      lines = out.lines.map(&:chomp).grep(/\A(MARK|SOURCE|KILL) /)
      expected = [
        'MARK alpha true', 'SOURCE alpha [";kill alpha"]', 'KILL alpha',
        'MARK ghost true', 'SOURCE ghost [";stop ghost"]', 'KILL ghost'
      ]
      expect(lines).to eq(expected)
    end

    it 'matches a named script by prefix when there is no exact match' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) { [fake_script('alphabet')] }
        Script.define_singleton_method(:hidden) { [] }
        do_client(';kill alpha')
      RUBY
      expect(out).to include('KILL alphabet')
    end

    it 'reports a named script that is not running' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:running) { [] }
        Script.define_singleton_method(:hidden) { [] }
        do_client(';kill nosuch')
      RUBY
      expect(out).to include("R:--- Lich: nosuch does not appear to be running!")
    end
  end

  describe 'listing' do
    it 'lists running scripts for ;list and ;l, marking paused ones' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) { [fake_script('a'), fake_script('b', paused: true)] }
        Script.define_singleton_method(:hidden) { [fake_script('secret')] }
        do_client(';list')
      RUBY
      expect(out).to include('R:--- Lich: a, b (paused)')
      expect(out).not_to include('secret')
    end

    it 'includes hidden scripts for ;listall and ;la' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) { [fake_script('a')] }
        Script.define_singleton_method(:hidden) { [fake_script('secret')] }
        do_client(';la')
      RUBY
      expect(out).to include('secret')
    end

    it 'reports when no scripts are active' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:running) { [] }
        do_client(';list')
      RUBY
      expect(out).to include('R:--- Lich: no active scripts')
    end
  end

  describe 'starting scripts' do
    it 'passes force through for ;force <name> and ;force <name> <args>' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:start) { |*a| puts "START \#{a.inspect}" }
        do_client(';force foo')
        do_client(';force foo bar baz')
      RUBY
      expect(out).to include('START ["foo", {force: true}]').or include('START ["foo", {:force=>true}]')
      expect(out).to include('START ["foo", "bar baz", {force: true}]').or include('START ["foo", "bar baz", {:force=>true}]')
    end

    it 'treats an unmatched command as a script name, with and without args' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:start) { |*a| puts "START \#{a.inspect}" }
        do_client(';someScript')
        do_client(';someScript arg1 arg2')
      RUBY
      expect(out).to include('START ["someScript"]')
      expect(out).to include('START ["someScript", "arg1 arg2"]')
    end

    it 'routes ;exec and ;e through ExecScript, with q marking quiet' do
      out = probe(<<~RUBY)
        ExecScript.define_singleton_method(:start) { |data, opts| puts "EXEC \#{data.inspect} quiet=\#{opts[:quiet].inspect}" }
        do_client(';e puts 1')
        do_client(';eq puts 2')
      RUBY
      expect(out).to include('EXEC "puts 1" quiet=nil')
      expect(out).to include('EXEC "puts 2" quiet="q"')
    end

    it 'routes ;execname and ;en through ExecScript with a name' do
      out = probe(<<~RUBY)
        ExecScript.define_singleton_method(:start) { |data, opts| puts "EXEC \#{data.inspect} name=\#{opts[:name].inspect}" }
        do_client(';en my-job puts 1')
      RUBY
      expect(out).to include('EXEC "puts 1" name="my-job"')
    end
  end

  describe 'sending to scripts' do
    it 'broadcasts for ;send <msg>' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) { [fake_script('a')] }
        Script.define_singleton_method(:hidden) { [] }
        Script.define_singleton_method(:new_downstream) { |msg| puts "DOWNSTREAM \#{msg.inspect}" }
        do_client(';send hello there')
      RUBY
      expect(out).to include('R:--- sent: hello there')
      expect(out).to include('DOWNSTREAM "hello there"')
    end

    it 'targets one script for ;send to <name> <msg>' do
      out = probe(<<~RUBY)
        #{fake_script_helper}
        Script.define_singleton_method(:running) { [fake_script('alpha')] }
        Script.define_singleton_method(:hidden) { [] }
        do_client(';send to alpha hello')
      RUBY
      expect(out).to include("R:--- sent to 'alpha': hello")
    end

    it 'reports an unknown target for ;send to' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:running) { [] }
        Script.define_singleton_method(:hidden) { [] }
        do_client(';send to nosuch hello')
      RUBY
      expect(out).to include("R:--- Lich: 'nosuch' does not match any active script!")
    end

    it 'reports when there is nothing to broadcast to' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:running) { [] }
        Script.define_singleton_method(:hidden) { [] }
        do_client(';send hello')
      RUBY
      expect(out).to include('R:--- Lich: no active scripts to send to.')
    end
  end

  describe 'display toggles' do
    uniform = UNIFORM_DISPLAY_TOGGLES

    # UNIFORM_DISPLAY_TOGGLES is hand-typed on purpose: it characterizes what
    # the original if/elsif chain did, so it has to be written down
    # independently of the table the refactor introduced. Deriving it from
    # DISPLAY_TOGGLES would make this spec agree with the production table by
    # construction and stop testing anything.
    #
    # The cost of that independence is drift -- edit an accessor or message in
    # DISPLAY_TOGGLES, or add a seventh toggle, and this fixture would quietly
    # stop covering it while still passing. So assert the two agree: the
    # characterization stays independent, and a change on either side that
    # isn't mirrored fails loudly here instead of silently narrowing coverage.
    it 'covers exactly the production toggle table' do
      require 'common/client_commands'

      production = Lich::Common::ClientCommands::DISPLAY_TOGGLES.to_h do |word, accessor, description|
        # Patterns carry a trailing "?" for the optional plural ("exits?");
        # the command word the fixture keys on is the pattern without it.
        [word.delete_suffix('?'), [accessor.to_s, "Changing Lich to display #{description} to"]]
      end

      expect(uniform).to eq(production)
    end

    # Driven in one probe rather than one per toggle: each subprocess costs
    # about a second, and six near-identical branches do not need six of them.
    # The per-toggle expectations below still fail individually.
    before(:context) do
      setup = uniform.map { |word, (accessor, _)| <<~RUBY }.join("\n")
        Lich.define_singleton_method(:#{accessor}) { false }
        Lich.define_singleton_method(:#{accessor}=) { |v| puts "SET #{accessor}=\#{v}" }
        do_client(';display #{word}')
        do_client(';display #{word} true')
        do_client(';display #{word} false')
      RUBY
      @toggle_output = probe(setup)
    end

    # The same six, but reading true, so the read-negate path is pinned in
    # both directions rather than only false -> true.
    before(:context) do
      setup = uniform.map { |word, (accessor, _)| <<~RUBY }.join("\n")
        Lich.define_singleton_method(:#{accessor}) { true }
        Lich.define_singleton_method(:#{accessor}=) { |v| puts "SET #{accessor}=\#{v}" }
        do_client(';display #{word}')
      RUBY
      @toggle_from_true = probe(setup)
    end

    def toggle_output = @toggle_output
    def toggle_from_true = @toggle_from_true

    uniform.each do |word, (accessor, message)|
      it "toggles #{word} from its current value and honors an explicit argument" do
        expect(toggle_output).to include("R:#{message} true")
        expect(toggle_output).to include("R:#{message} false")
        # bare toggle (from false) + explicit true, then explicit false
        expect(toggle_output.scan(/SET #{accessor}=true/).length).to eq(2)
        expect(toggle_output.scan(/SET #{accessor}=false/).length).to eq(1)
      end

      it "toggles #{word} back off when it is currently on" do
        expect(toggle_from_true).to include("R:#{message} false")
        expect(toggle_from_true).to include("SET #{accessor}=false")
      end
    end

    it 'accepts plural spellings for exits, stringprocs and roomlinks' do
      out = probe(<<~RUBY)
        %w[display_exits display_stringprocs display_room_links].each do |a|
          Lich.define_singleton_method(a) { false }
          Lich.define_singleton_method("\#{a}=") { |v| puts "SET \#{a}" }
        end
        do_client(';display exit')
        do_client(';display stringproc')
        do_client(';display roomlink')
      RUBY
      expect(out).to include('SET display_exits')
      expect(out).to include('SET display_stringprocs')
      expect(out).to include('SET display_room_links')
    end
  end

  describe 'debug logs' do
    it 'shows current settings for bare ;debuglogs' do
      out = probe(<<~RUBY)
        Lich.define_singleton_method(:max_debug_logs) { 7 }
        do_client(';debuglogs')
      RUBY
      expect(out).to include('R:--- Lich: Debug Log Retention ---')
      expect(out).to include('Current limit:  7 files')
    end

    it 'sets the limit for ;debuglogs <n>' do
      out = probe(<<~RUBY)
        Lich.define_singleton_method(:max_debug_logs) { @l || 0 }
        Lich.define_singleton_method(:max_debug_logs=) { |v| @l = v; puts "SET \#{v}" }
        do_client(';debuglogs 25')
      RUBY
      expect(out).to include('SET 25')
      expect(out).to include('R:--- Lich: debug log retention set to 25 files')
    end

    it 'rejects a non-numeric argument' do
      out = probe(<<~RUBY)
        Lich.define_singleton_method(:max_debug_logs) { 7 }
        do_client(';debuglogs abc')
      RUBY
      expect(out).to include('R:--- Lich: invalid argument. Usage: ;debuglogs [number]')
    end

    # The real accessors from lib/lich.rb against an in-memory database, as in
    # 'persisted display command failures' below.
    def real_retention_setup
      <<~'RUBY'
        require 'sqlite3'
        load './lib/lich.rb'
        db = SQLite3::Database.new(':memory:')
        db.execute('CREATE TABLE lich_settings (name TEXT PRIMARY KEY, value TEXT)')
        Lich.define_singleton_method(:db) { db }
        Lich.define_singleton_method(:sleep) { |_| nil }
        Lich.define_singleton_method(:log) { |_| nil }
        stored = -> { SQLite3::Database.instance_method(:get_first_value).bind_call(db, "SELECT value FROM lich_settings WHERE name='max_debug_logs'") }
        Script.define_singleton_method(:running) { [] }
      RUBY
    end

    it 'reports a failed save without announcing success, keeps the old limit and lets the next command run' do
      out = probe(<<~RUBY)
        #{real_retention_setup}
        do_client(';debuglogs 30')
        attempts = 0
        db.define_singleton_method(:execute) do |*|
          attempts += 1
          raise 'unbounded command write' if attempts > 2
          raise SQLite3::BusyException, 'database is locked'
        end
        do_client(';debuglogs 50')
        puts "ATTEMPTS \#{attempts}"
        puts "LIMIT \#{Lich.max_debug_logs}"
        puts "STORED \#{stored.call}"
        do_client(';debuglogs')
        do_client(';list')
      RUBY
      expect(out).to include('R:--- Lich: debug log retention set to 30 files')
      expect(out).to include('R:--- Lich: could not update debug log retention: database is locked')
      expect(out).not_to include('set to 50')
      expect(out).to include('ATTEMPTS 2', 'LIMIT 30', 'STORED 30', 'Current limit:  30 files')
      expect(out).to include('R:--- Lich: no active scripts')
    end

    it 'reports a failed first read and shows no part of the report' do
      out = probe(<<~RUBY)
        #{real_retention_setup}
        db.execute("INSERT INTO lich_settings(name,value) VALUES('max_debug_logs','42')")
        attempts = 0
        real_read = db.method(:get_first_value)
        db.define_singleton_method(:get_first_value) do |*|
          attempts += 1
          raise 'unbounded command read' if attempts > 2
          raise SQLite3::BusyException, 'database is locked'
        end
        do_client(';debuglogs')
        puts "ATTEMPTS \#{attempts}"
        do_client(';list')
        db.define_singleton_method(:get_first_value) { |*args| real_read.call(*args) }
        do_client(';debuglogs')
      RUBY
      expect(out.scan('R:--- Lich: could not read debug log retention: database is locked').length).to eq(1)
      expect(out).to include('ATTEMPTS 2', 'R:--- Lich: no active scripts')
      expect(out.scan('Debug Log Retention ---').length).to eq(1)
      expect(out).to include('Current limit:  42 files')
    end

    it 'saves on the second attempt after one busy answer' do
      out = probe(<<~RUBY)
        #{real_retention_setup}
        attempts = 0
        real_execute = db.method(:execute)
        db.define_singleton_method(:execute) do |*args|
          attempts += 1
          raise SQLite3::BusyException, 'database is locked' if attempts == 1
          real_execute.call(*args)
        end
        do_client(';debuglogs 50')
        puts "ATTEMPTS \#{attempts}"
        puts "STORED \#{stored.call}"
      RUBY
      expect(out).to include('R:--- Lich: debug log retention set to 50 files', 'ATTEMPTS 2', 'STORED 50')
      expect(out).not_to include('could not')
    end
  end

  describe ';scriptlog <script>' do
    def debuglog_helper
      <<~RUBY
        def logging_script(name, opens: true)
          s = Object.new
          s.define_singleton_method(:name) { name }
          s.define_singleton_method(:debug_log?) { @open == true }
          s.define_singleton_method(:debug_log_path) { @open ? "/logs/\#{name}/run.log" : nil }
          s.define_singleton_method(:debug_log_dir) { "/logs/\#{name}" }
          s.define_singleton_method(:debug_log=) do |v|
            puts "DEBUG_LOG= \#{v}"
            @open = v && opens
          end
          s
        end
      RUBY
    end

    def debuglog_probe(lines, running: ['bigshot'], hidden: [], opens: true)
      probe(<<~RUBY)
        #{debuglog_helper}
        running = #{running.inspect}.map { |n| logging_script(n, opens: #{opens}) }
        hidden = #{hidden.inspect}.map { |n| logging_script(n, opens: #{opens}) }
        Script.define_singleton_method(:running) { running }
        Script.define_singleton_method(:hidden) { hidden }
        #{lines.map { |l| "do_client(#{l.inspect})" }.join("\n")}
      RUBY
    end

    it 'turns a running script\'s debug log on and off, with on/off and true/false' do
      out = debuglog_probe([';scriptlog bigshot on', ';scriptlog bigshot off', ';scriptlog bigshot true', ';scriptlog bigshot FALSE'])
      expect(out.scan('DEBUG_LOG= true').length).to eq(2)
      expect(out.scan('DEBUG_LOG= false').length).to eq(2)
      expect(out).to include('R:--- Lich: debug log on for bigshot: /logs/bigshot/run.log')
      expect(out).to include('R:--- Lich: debug log off for bigshot: /logs/bigshot/run.log')
    end

    it 'reports the state with no on/off' do
      out = debuglog_probe([';scriptlog bigshot', ';scriptlog bigshot on', ';scriptlog bigshot'])
      expect(out).to include('R:--- Lich: bigshot has no debug log open; its logs go to /logs/bigshot')
      expect(out).to include('R:--- Lich: bigshot is logging to /logs/bigshot/run.log')
    end

    it 'finds a script by prefix, and a hidden one' do
      out = debuglog_probe([';scriptlog big on', ';scriptlog quiet on'], hidden: ['quietscript'])
      expect(out).to include('R:--- Lich: debug log on for bigshot: /logs/bigshot/run.log')
      expect(out).to include('R:--- Lich: debug log on for quietscript: /logs/quietscript/run.log')
    end

    it 'says so when the script is not running, or the log could not open, or it had none' do
      out = debuglog_probe([';scriptlog eloot on'])
      expect(out).to include('R:--- Lich: eloot does not appear to be running!')
      out = debuglog_probe([';scriptlog bigshot on'], opens: false)
      expect(out).to include('R:--- Lich: could not open a debug log for bigshot; see the Lich log')
      out = debuglog_probe([';scriptlog bigshot off'])
      expect(out).to include('R:--- Lich: bigshot had no debug log open')
    end

    it 'shows usage for a bare ;scriptlog instead of starting a script' do
      out = debuglog_probe([';scriptlog'])
      expect(out).to include('R:--- Lich: usage: ;scriptlog <script name> [on|off]')
      expect(out).not_to include('DEBUG_LOG=')
    end

    it 'rejects a state other than on/off/true/false without touching the script' do
      out = debuglog_probe([';scriptlog bigshot maybe'])
      expect(out).to include('R:--- Lich: usage: ;scriptlog <script name> [on|off]')
      expect(out).not_to include('DEBUG_LOG=')
    end

    it "leaves ;debuglog and ;debuglogs to Lich's own retention command" do
      out = probe(<<~RUBY)
        Lich.define_singleton_method(:max_debug_logs) { @l || 0 }
        Lich.define_singleton_method(:max_debug_logs=) { |v| @l = v }
        do_client(';debuglog 25')
        do_client(';debuglogs bigshot')
      RUBY
      expect(out).to include('R:--- Lich: debug log retention set to 25 files')
      expect(out).to include('R:--- Lich: invalid argument. Usage: ;debuglogs [number]')
    end
  end

  describe 'lich5-update' do
    it 'passes arguments through and defaults to --help with none' do
      out = probe(<<~RUBY)
        module Lich; module Util; module Update
          def self.request(arg) = puts("UPDATE \#{arg.inspect}")
        end; end; end
        do_client(';l5u --announce')
        do_client(';lich5-update')
      RUBY
      expect(out).to include('UPDATE "--announce"')
      expect(out).to include('UPDATE "--help"')
    end
  end

  describe 'game gating' do
    it 'runs ;magic only for GemStone' do
      gs = probe(<<~RUBY, game: 'GSIV')
        Object.const_set(:Effects, Module.new)
        Effects.define_singleton_method(:display) { puts 'MAGIC' }
        do_client(';magic')
      RUBY
      expect(gs).to include('MAGIC')

      dr = probe(<<~RUBY, game: 'DR')
        Script.define_singleton_method(:start) { |*a| puts "START \#{a.inspect}" }
        do_client(';magic')
      RUBY
      # Not a GS session, so it falls through to the catch-all as a script name.
      expect(dr).to include('START ["magic"]')
    end

    it 'sends the bank account command for ;banks on GemStone' do
      out = probe(<<~RUBY, game: 'GSIV')
        Object.const_set(:Game, Module.new) unless Object.const_defined?(:Game)
        Game.define_singleton_method(:_puts) { |s| puts "GAME \#{s}" }
        do_client(';banks')
      RUBY
      expect(out).to include('GAME <c>bank account')
    end
  end

  describe 'non-command input' do
    it 'passes ordinary game commands straight upstream' do
      out = probe(<<~RUBY)
        Object.const_set(:Game, Module.new) unless Object.const_defined?(:Game)
        Game.define_singleton_method(:_puts) { |s| puts "GAME \#{s.inspect}" }
        $offline_mode = false
        do_client('look')
      RUBY
      expect(out).to include('GAME "look"')
    end

    it 'refuses to send upstream in offline mode' do
      out = probe(<<~RUBY)
        $offline_mode = true
        do_client('look')
      RUBY
      expect(out).to include('R:--- Lich: offline mode: ignoring look')
    end

    it 'accepts a command wrapped in <c>' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:running) { [] }
        do_client('<c>;k')
      RUBY
      expect(out).to include('R:--- Lich: no scripts to kill')
    end
  end

  # Trust only ever worked under the Ruby 2.0-2.2 $SAFE model. On every
  # supported Ruby all three branches answer with the unavailable message --
  # which IS the current behavior, so that is what gets pinned. These also
  # stand in for the ordering claim that ;lt must precede ;list: it need not
  # (the list pattern cannot match "lt"), so ;lt is pinned by its output.
  describe 'trust' do
    it 'reports trust as unavailable on a modern Ruby' do
      out = probe(<<~RUBY)
        do_client(';trust foo')
        do_client(';distrust foo')
        do_client(';untrust foo')
      RUBY
      expect(out.scan(/R:--- Lich: this feature isn't available in this version of Ruby/).length).to eq(3)
    end

    it 'routes ;lt and ;list trusted to the trusted listing, not the script list' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:running) { [] }
        Script.define_singleton_method(:hidden) { [] }
        do_client(';lt')
        do_client(';list trusted')
      RUBY
      expect(out.scan(/R:--- Lich: this feature isn't available in this version of Ruby/).length).to eq(2)
      expect(out).not_to include('no active scripts')
    end
  end

  describe 'settings' do
    it 'writes a ;set toggle to the settings table' do
      out = probe(<<~RUBY)
        db = Object.new
        db.define_singleton_method(:execute) { |sql, args| puts "DB \#{args.inspect}" }
        Lich.define_singleton_method(:db) { db }
        do_client(';set foo on')
      RUBY
      expect(out).to include('DB ["foo", "on"]')
      expect(out).to include('R:--- Lich: toggle foo set on')
    end

    it 'retries a busy ;set write once and reports success when contention clears' do
      out = probe(<<~RUBY)
        require 'sqlite3'
        db = Object.new
        attempts = 0
        db.define_singleton_method(:execute) do |sql, args|
          attempts += 1
          raise SQLite3::BusyException, 'database is locked' if attempts == 1

          puts "DB \#{args.inspect}"
        end
        Object.send(:define_method, :sleep) { |seconds| puts "SLEEP \#{seconds}" }
        Lich.define_singleton_method(:db) { db }
        do_client(';set foo off')
        puts "ATTEMPTS \#{attempts}"
      RUBY
      expect(out).to include('ATTEMPTS 2', 'SLEEP 0.1', 'DB ["foo", "off"]')
      expect(out.scan('R:--- Lich: toggle foo set off').length).to eq(1)
      expect(out).not_to include('could not set toggle')
    end

    it 'bounds a persistently locked ;set write and lets later dispatch succeed' do
      out = probe(<<~RUBY)
        require 'sqlite3'
        require 'tmpdir'
        require 'common/client_input_dispatcher'
        Dir.mktmpdir('lich-set-busy') do |dir|
          path = File.join(dir, 'settings.db3')
          db = SQLite3::Database.new(path)
          holder = SQLite3::Database.new(path)
          begin
            db.execute('CREATE TABLE lich_settings (name TEXT PRIMARY KEY, value TEXT)')
            db.execute("INSERT INTO lich_settings VALUES ('foo', 'off')")
            # Keep the real per-attempt SQLite wait, shortened for this spec.
            db.busy_timeout(25)
            attempts = 0
            db.define_singleton_method(:execute) do |*args|
              attempts += 1
              raise 'set exceeded two attempts' if attempts > 2

              super(*args)
            end
            holder.execute('BEGIN IMMEDIATE')
            Lich.define_singleton_method(:db) { db }
            Object.send(:define_method, :sleep) { |seconds| puts "SLEEP \#{seconds}" }
            dispatcher = Lich::Common::ClientInputDispatcher
            dispatcher.dispatch(';set foo on') { |line| do_client(line) }
            puts "ATTEMPTS \#{attempts}"
            holder.execute('ROLLBACK')
            puts "UNCHANGED \#{db.get_first_value("SELECT value FROM lich_settings WHERE name = 'foo'")}"
            attempts = 0
            dispatcher.dispatch(';set foo on') { |line| do_client(line) }
            puts "RECOVERED \#{db.get_first_value("SELECT value FROM lich_settings WHERE name = 'foo'")}"
          ensure
            holder.close
            db.close
          end
        end
      RUBY
      expect(out).to include('ATTEMPTS 2', 'UNCHANGED off', 'RECOVERED on')
      expect(out.scan('SLEEP 0.1').length).to eq(1)
      failure = 'R:--- Lich: could not set toggle foo: database is busy; try again.'
      success = 'R:--- Lich: toggle foo set on'
      expect(out.scan(failure).length).to eq(1)
      expect(out.scan(success).length).to eq(1)
      expect(out.index(failure)).to be < out.index(success)
    end

    it 'passes a ;hmr pattern to HMR.reload as a regex' do
      out = probe(<<~RUBY)
        Object.const_set(:HMR, Module.new) unless Object.const_defined?(:HMR)
        HMR.define_singleton_method(:reload) { |rx| puts "RELOAD \#{rx.inspect}" }
        do_client(';hmr foo.*bar')
      RUBY
      expect(out).to include('RELOAD /foo.*bar/')
    end
  end

  # ;hmr, ;kill/;pause/;unpause <name> and ;send to <name> compile what the
  # user typed into a Regexp. A typo that is not a valid regex must come back
  # as one plain "invalid pattern" line and let do_client finish (the
  # UPSTREAM marker is printed by Script.new_upstream, do_client's last
  # step), rather than raising out of the command handler.
  describe 'user-supplied patterns that are not valid regexes' do
    def bad_pattern_probe(command, running: [], hidden: [], binary: false)
      probe(<<~RUBY)
        #{fake_script_helper}
        Object.const_set(:HMR, Module.new) unless Object.const_defined?(:HMR)
        HMR.define_singleton_method(:reload) { |rx| puts "RELOAD \#{rx.inspect}" }
        Script.define_singleton_method(:running) { #{running.inspect}.map { |n| fake_script(n) } }
        Script.define_singleton_method(:hidden) { #{hidden.inspect}.map { |n| fake_script(n) } }
        Script.define_singleton_method(:new_upstream) { |line| puts "UPSTREAM \#{line}" }
        Lich.define_singleton_method(:log) { |msg| puts "LOG \#{msg}" }
        do_client(#{command.inspect}#{'.b' if binary})
      RUBY
    end

    it 'reports an unbalanced ;hmr pattern instead of raising' do
      out = bad_pattern_probe(';hmr (')
      expect(out).to include('R:--- Lich: error: invalid pattern "(": end pattern with unmatched parenthesis')
      expect(out).not_to include('RELOAD')
      expect(out).to include('UPSTREAM ;hmr (')
    end

    it 'reports a ;hmr pattern Ruby rejects as a bad escape without a backtrace' do
      out = bad_pattern_probe(';hmr lib\\')
      # Shown as typed: one backslash, not the doubled String#inspect form.
      expect(out).to include('R:--- Lich: error: invalid pattern "lib\\": too short escape sequence')
      expect(out).not_to include("\t")
      expect(out).not_to include('LOG')
      expect(out).to include('UPSTREAM')
    end

    it 'keeps the forward-slash hint for a ;hmr pattern with a \\u escape' do
      out = bad_pattern_probe(';hmr lib\\users')
      # The hint names \u, so the pattern must show \u too, not \\u.
      expect(out).to include('R:--- Lich: error: invalid pattern "lib\\users": invalid Unicode escape')
      expect(out).to include('R:--- Lich: \\u is unicode escape, did you mean to use a / instead?')
      expect(out).not_to include('RELOAD')

      # As on main, only a bare \u gets the hint, not a bad \u{...} list.
      out = bad_pattern_probe(';hmr lib\\u{zz}')
      expect(out).to include('R:--- Lich: error: invalid pattern "lib\\u{zz}": invalid Unicode list')
      expect(out).not_to include('did you mean')
    end

    it 'reports an invalid ;kill/;pause/;unpause name pattern and touches no script' do
      out = bad_pattern_probe(';kill (', running: ['alpha'])
      expect(out).to include('R:--- Lich: error: invalid pattern "(": end pattern with unmatched parenthesis')
      expect(out).not_to include('KILL')
      # One line: the handler stops there, with no "not running" after it.
      expect(out).not_to include('does not appear to be running')
      expect(out).to include('UPSTREAM ;kill (')

      out = bad_pattern_probe(';pause [', running: ['alpha'])
      expect(out).to include('R:--- Lich: error: invalid pattern "[": premature end of char-class')
      expect(out).not_to include('PAUSE')
    end

    it 'still kills an exact name that is not a valid regex' do
      out = bad_pattern_probe(';kill (', running: ['(', 'alpha'])
      expect(out).to include('KILL (')
      expect(out).not_to include('invalid pattern')

      out = bad_pattern_probe(';kill (', running: ['alpha'], hidden: ['('])
      expect(out).to include('KILL (')
      expect(out).not_to include('invalid pattern')
    end

    it 'still sends to an exact name that is not a valid regex' do
      out = bad_pattern_probe(';send to ( hello', running: ['(', 'alpha'])
      expect(out).to include("R:--- sent to '(': hello")
      expect(out).not_to include('invalid pattern')
    end

    # The fallback the helper now builds must stay what /^name/i was:
    # anchored at the start, case-insensitive, running scripts then hidden.
    it 'keeps the ;kill and ;send to name fallback an anchored, case-insensitive prefix match' do
      out = bad_pattern_probe(';kill ALP', running: ['xalpha'], hidden: ['alphabet'])
      expect(out).to include('KILL alphabet')
      expect(out).not_to include('KILL xalpha')

      out = bad_pattern_probe(';send to ALP hello', running: ['xalpha'], hidden: ['alphabet'])
      expect(out).to include("R:--- sent to 'alphabet': hello")
    end

    # Lines read from the client socket are BINARY, so a non-ASCII pattern
    # arrives as raw bytes. They go back out as typed, not as \xC3\xA9.
    it 'shows a non-ASCII pattern from the client socket as typed' do
      e_acute = [0xC3, 0xA9].pack('C*').force_encoding(Encoding::UTF_8) # U+00E9
      out = bad_pattern_probe(";kill #{e_acute}(", running: ['alpha'], binary: true)
      expect(out).to include("R:--- Lich: error: invalid pattern \"#{e_acute}(\": end pattern with unmatched parenthesis")
      expect(out).not_to include('\\x')
    end

    it 'reports an invalid ;send to name pattern and sends nothing' do
      out = bad_pattern_probe(';send to ( hello', running: ['alpha'])
      expect(out).to include('R:--- Lich: error: invalid pattern "(": end pattern with unmatched parenthesis')
      expect(out).not_to include('sent to')
      expect(out).not_to include('does not match any active script')
      expect(out).to include('UPSTREAM ;send to ( hello')
    end
  end

  describe 'infomon and sk (GemStone)' do
    it 'routes the infomon subcommands' do
      out = probe(<<~RUBY, game: 'GSIV')
        ExecScript.define_singleton_method(:start) { |code, _| puts "EXEC \#{code}" }
        Object.const_set(:Infomon, Module.new) unless Object.const_defined?(:Infomon)
        Infomon.define_singleton_method(:show) { |full| puts "SHOW full=\#{full}" }
        Infomon.define_singleton_method(:get_bool) { |_| false }
        Infomon.define_singleton_method(:set) { |k, v| puts "SET \#{k}=\#{v}" }
        do_client(';infomon sync')
        do_client(';infomon reset')
        do_client(';infomon show')
        do_client(';infomon show full')
        do_client(';infomon show FULL')
        do_client(';infomon effects')
      RUBY
      expect(out).to include('EXEC Infomon.sync')
      expect(out).to include('EXEC Infomon.redo!')
      expect(out).to include('SET infomon.show_durations=true')
      expect(out).to include('SHOW full=false') # bare ;infomon show
      # Both spellings of the argument ask for the complete listing. Before
      # this branch neither did: the capture included the leading space, so
      # " full" never equalled 'full'.
      expect(out.scan(/SHOW full=true/).length).to eq(2)
    end

    it 'passes ;sk arguments through to SK.main' do
      out = probe(<<~RUBY, game: 'GSIV')
        Object.const_set(:SK, Module.new) unless Object.const_defined?(:SK)
        SK.define_singleton_method(:main) { |a, b| puts "SK \#{a.inspect} \#{b.inspect}" }
        do_client(';sk add 1 2')
        do_client(';sk help')
        do_client(';sk')
      RUBY
      expect(out).to include('SK "add" "1 2"')
      expect(out).to include('SK "help" nil')
      expect(out).to include('SK nil nil')
    end
  end

  # DragonRealms-only branches, none of which run under a GS session.
  describe 'DragonRealms-only commands' do
    it 'toggles display flaguid' do
      out = probe(<<~RUBY, game: 'DR')
        Lich.define_singleton_method(:hide_uid_flag) { false }
        Lich.define_singleton_method(:hide_uid_flag=) { |v| puts "SET \#{v}" }
        do_client(';display flaguid')
      RUBY
      expect(out).to include('SET true')
      expect(out).to include('R:Changing Lich to NOT display Room Title RealIDs')
    end

    it 'shows and sets display roomid placement' do
      out = probe(<<~RUBY, game: 'DR')
        Lich.define_singleton_method(:display_roomid_location) { 'title' }
        Lich.define_singleton_method(:display_roomid_location=) { |v| puts "SET \#{v}" }
        do_client(';display roomid')
        do_client(';display roomid both')
      RUBY
      expect(out).to include('R:DragonRealms room id / RealID display placement is currently: title')
      expect(out).to include('SET both')
    end

    it 'toggles and sets display descflag' do
      out = probe(<<~RUBY, game: 'DR')
        Lich.define_singleton_method(:follow_description_flag) { false }
        Lich.define_singleton_method(:follow_description_flag=) { |v| puts "SET \#{v}" }
        do_client(';display descflag')
        do_client(';display descflag false')
      RUBY
      expect(out).to include('SET true')
      expect(out).to include('SET false')
      expect(out).to include('R:Changing Lich to hide the room description while FLAG DESCRIPTION is OFF to true')
    end

    # on/off set the value, as for ;display expgains. Captured only true|false,
    # "off" fell through to the toggle and flipped the filter on.
    it 'sets display descflag with on and off instead of toggling' do
      out = probe(<<~RUBY, game: 'DR')
        state = false
        Lich.define_singleton_method(:follow_description_flag) { state }
        Lich.define_singleton_method(:follow_description_flag=) { |v| state = v; puts "SET \#{v}" }
        do_client(';display descflag off')
        do_client(';display descflag ON')
        do_client(';display descflag on')
        do_client(';display descflag Off')
      RUBY
      expect(out.scan(/^SET \w+/)).to eq(['SET false', 'SET true', 'SET true', 'SET false'])
    end

    # Anchored like ;display expgains: other text after the command is not a
    # toggle, and falls through to the script lookup as any unknown command.
    it 'does not take display descflag followed by other text' do
      out = probe(<<~RUBY, game: 'DR')
        Lich.define_singleton_method(:follow_description_flag) { false }
        Lich.define_singleton_method(:follow_description_flag=) { |v| puts "SET \#{v}" }
        Script.define_singleton_method(:start) { |*a| puts "START \#{a.inspect}" }
        do_client(';display descflag offf')
      RUBY
      expect(out).not_to include('SET')
      expect(out).to include('START ["display", "descflag offf"]')
    end

    it 'routes the banks variants' do
      out = probe(<<~RUBY, game: 'DR')
        module Lich; module DragonRealms; module DRBanking
          %i[display_banks display_banks_all reset_character! reset_all!].each do |m|
            define_singleton_method(m) { puts "BANK \#{m}" }
          end
        end; end; end
        do_client(';banks')
        do_client(';banks all')
        do_client(';banks reset')
        do_client(';banks reset all')
      RUBY
      expect(out).to include('BANK display_banks')
      expect(out).to include('BANK display_banks_all')
      expect(out).to include('BANK reset_character!')
      expect(out).to include('BANK reset_all!')
    end

    it 'refuses display expgains while exp-monitor is running' do
      out = probe(<<~RUBY, game: 'DR')
        Object.send(:define_method, :running?) { |_| true }
        do_client(';display expgains')
      RUBY
      expect(out).to include('R:Error: exp-monitor.lic script is currently running')
    end

    it 'toggles display expgains and inlineexp when free to' do
      out = probe(<<~RUBY, game: 'DR')
        Object.send(:define_method, :running?) { |_| false }
        Lich.define_singleton_method(:display_expgains) { false }
        Lich.define_singleton_method(:display_expgains=) { |v| puts "EXPGAINS=\#{v}" }
        Object.const_set(:DRExpMonitor, Module.new) unless Object.const_defined?(:DRExpMonitor)
        DRExpMonitor.define_singleton_method(:start) { puts 'MON START' }
        DRExpMonitor.define_singleton_method(:stop) { puts 'MON STOP' }
        DRExpMonitor.define_singleton_method(:inline_display?) { false }
        DRExpMonitor.define_singleton_method(:inline_display=) { |v| puts "INLINE=\#{v}" }
        do_client(';display expgains on')
        do_client(';display expgains off')
        do_client(';display inlineexp')
      RUBY
      expect(out).to include('EXPGAINS=true')
      expect(out).to include('MON START')
      expect(out).to include('EXPGAINS=false')
      expect(out).to include('MON STOP')
      expect(out).to include('INLINE=true')
    end

    # A front-end macro or a paste delivers both lines in one burst, so the
    # second command runs before the stopped reporter thread has finished
    # dying. That thread must not switch off the one the second command
    # started.
    it 'keeps reporting on after display expgains off and on in one burst' do
      out = probe(<<~RUBY, game: 'DR')
        require 'dragonrealms/drinfomon/drvariables'
        require 'dragonrealms/drinfomon/drskill'
        require 'dragonrealms/drinfomon/drexpmonitor'
        require './spec/support/drexpmonitor_reporters'
        Lich::DragonRealms::DRExpMonitor.class_variable_set(:@@report_interval, 0.05)
        Object.send(:define_method, :running?) { |_| false }
        reporters = -> { DRExpMonitorReporters.threads }
        do_client(';display expgains on')
        sleep 0.2
        first = reporters.call
        do_client(';display expgains off')
        do_client(';display expgains on')
        first.each { |t| t.join(2) }
        sleep 0.2 # several of the survivor's loop checks
        puts "ACTIVE=\#{DRExpMonitor.active?}"
        puts "REPORTERS=\#{reporters.call.size}"
        puts "SETTING=\#{Lich.display_expgains}"
      RUBY
      expect(out).to include('R:Disabling real-time experience gain reporting')
      expect(out).to include('R:Enabling real-time experience gain reporting')
      expect(out).to include('ACTIVE=true')
      expect(out).to include('REPORTERS=1')
      expect(out).to include('SETTING=true')
    end

    it 'shows the experience monitor status' do
      out = probe(<<~RUBY, game: 'DR')
        Lich.define_singleton_method(:display_expgains) { true }
        Object.const_set(:DRExpMonitor, Module.new) unless Object.const_defined?(:DRExpMonitor)
        DRExpMonitor.define_singleton_method(:inline_display?) { false }
        DRExpMonitor.define_singleton_method(:active?) { true }
        do_client(';display exp-status')
      RUBY
      expect(out).to include('R:DragonRealms Experience Monitor Status:')
      expect(out).to include('expgains:   ON')
      expect(out).to include('inlineexp:  OFF')
      expect(out).to include('reporter:   RUNNING')
    end
  end

  describe 'persisted display command failures' do
    # Load the real accessors only in the isolated probe, retaining its fake I/O.
    # @return [String] setup for a real in-memory display settings database
    def real_display_settings_setup
      <<~'RUBY'
        require 'sqlite3'
        load './lib/lich.rb'
        db = SQLite3::Database.new(':memory:')
        db.execute('CREATE TABLE lich_settings (name TEXT PRIMARY KEY, value TEXT)')
        Lich.define_singleton_method(:db) { db }
        Lich.define_singleton_method(:sleep) { |_| nil }
        Lich.define_singleton_method(:log) { |_| nil }
        Object.send(:define_method, :running?) { |_| false }
        Object.const_set(:DRExpMonitor, Module.new) unless Object.const_defined?(:DRExpMonitor)
        DRExpMonitor.define_singleton_method(:start) { puts 'MON START' }
        DRExpMonitor.define_singleton_method(:stop) { puts 'MON STOP' }
        display_settings = {
          'lichid' => :display_lichid, 'uid' => :display_uid,
          'exits' => :display_exits, 'stringprocs' => :display_stringprocs,
          'roomlinks' => :display_room_links, 'roommono' => :display_room_mono,
          'scriptwindow' => :display_script_window,
          'flaguid' => :hide_uid_flag, 'descflag' => :follow_description_flag,
          'expgains' => :display_expgains, 'roomid' => :display_roomid_location
        }
      RUBY
    end

    it 'reports failed writes without a success announcement, cache change or monitor side effect' do
      out = probe(<<~RUBY, game: 'DR')
        #{real_display_settings_setup}
        display_settings.each_value do |name|
          Lich.public_send("\#{name}=", name == :display_roomid_location ? 'line' : false)
        end
        attempts = 0
        db.define_singleton_method(:execute) do |*|
          attempts += 1
          raise 'unbounded command write' if attempts > 2
          raise SQLite3::BusyException, 'database is locked'
        end
        display_settings.each do |word, name|
          attempts = 0
          requested = word == 'roomid' ? 'both' : 'true'
          do_client(";display \#{word} \#{requested}")
          puts "ATTEMPTS \#{attempts}"
          puts "CACHE \#{name}=\#{Lich.public_send(name)}"
        end
        # A failed disable must not stop the monitor either.
        attempts = 0
        do_client(';display expgains off')
        puts "SAVED \#{db.get_first_value("SELECT count(*) FROM lich_settings WHERE value NOT IN ('false', 'line')")}"
        Script.define_singleton_method(:running) { [] }
        do_client(';list')
      RUBY
      expect(out.scan('R:--- Lich: could not update display settings: database is locked').length).to eq(12)
      expect(out.scan('ATTEMPTS 2').length).to eq(11)
      expect(out.scan(/^CACHE .*=(?:false|line)$/).length).to eq(11)
      expect(out).to include('SAVED 0', 'R:--- Lich: no active scripts')
      expect(out).not_to match(/R:Changing|R:Enabling|R:Disabling|MON START|MON STOP/)
    end

    it 'bounds failed lazy reads for toggles and status without false success or side effects' do
      out = probe(<<~RUBY, game: 'DR')
        #{real_display_settings_setup}
        attempts = 0
        db.define_singleton_method(:get_first_value) do |*|
          attempts += 1
          raise 'unbounded command read' if attempts > 2
          raise SQLite3::BusyException, 'database is locked'
        end
        display_settings.each do |word, name|
          attempts = 0
          do_client(";display \#{word}")
          puts "ATTEMPTS \#{attempts}"
          puts "UNRESOLVED \#{Lich.instance_variable_get(:@display_settings_cache)[name].nil?}"
        end
        attempts = 0
        do_client(';display exp-status')
        attempts = 0
        puts "PUBLIC \#{Lich.display_uid}"
        puts "STRICT_RESTORED \#{Thread.current[:lich_strict_display_reads].nil?}"
      RUBY
      expect(out.scan('could not update display settings: database is locked').length).to eq(10)
      expect(out.scan('could not read display settings: database is locked').length).to eq(2)
      expect(out.scan('ATTEMPTS 2').length).to eq(11)
      expect(out.scan('UNRESOLVED true').length).to eq(11)
      expect(out).to include('PUBLIC false', 'STRICT_RESTORED true')
      expect(out).not_to match(/R:Changing|R:Enabling|R:Disabling|MON START|MON STOP|Monitor Status:/)
    end

    it 'announces successful writes and starts or stops the monitor only after persistence' do
      out = probe(<<~RUBY, game: 'DR')
        #{real_display_settings_setup}
        db.define_singleton_method(:execute) do |query, params|
          super(query, params)
          puts "SAVED \#{params.first}"
        end
        display_settings.each do |word, _name|
          puts "COMMAND \#{word}"
          requested = word == 'roomid' ? 'both' : 'true'
          do_client(";display \#{word} \#{requested}")
        end
        puts 'COMMAND disable'
        do_client(';display expgains off')
      RUBY
      segments = out.split(/^COMMAND /).drop(1)
      expect(segments.length).to eq(12)
      segments.each do |segment|
        expect(segment).to match(/SAVED .*\nR:(?:Changing|Enabling|Disabling)/)
      end
      expect(out).to include("SAVED true\nR:Enabling real-time experience gain reporting\nMON START")
      expect(out).to include("SAVED false\nR:Disabling real-time experience gain reporting\nMON STOP")
    end
  end

  describe 'help' do
    it 'lists the built-in commands' do
      out = probe("do_client(';help')")
      expect(out).to include('R:Lich vtest')
      expect(out).to include('built-in commands:')
      expect(out).to include(';kd')
      expect(out).to include(';display scriptwindow      toggle the Lich Scripts window')
      expect(out).to include(';unpause                   resume the newest paused script, skipping children held by a parent')
    end
  end

  # The chain is first-match-wins. These are the pairs where the patterns
  # GENUINELY overlap -- both match the same input -- so the earlier branch
  # must stay ahead of the later one or the behavior changes. Each was
  # confirmed by checking that both regexes match the test's input.
  #
  # Deliberately NOT here: ;execname vs ;exec and ;lt vs ;list. Those look
  # like ordering constraints and are not. /^(?:exec|e)(q)? (.+)$/ requires a
  # space (or "q" then a space) straight after e/exec, so it cannot match
  # "en job ..." or "execname job ..."; and /^list\s?(?:all)?$|^l(?:a)?$/
  # cannot match "lt" or "list trusted". Those two commands route correctly
  # at any position, so a test asserting the order would be green whatever
  # the order -- false confidence. They are pinned by output instead, in
  # 'starting scripts' and 'trust' below.
  describe 'branch ordering' do
    it 'prefers exact ;debuglogs over the invalid-argument catch' do
      out = probe(<<~RUBY)
        Lich.define_singleton_method(:max_debug_logs) { 7 }
        do_client(';debuglogs')
      RUBY
      expect(out).to include('Debug Log Retention')
      expect(out).not_to include('invalid argument')
    end

    it 'prefers ;l5u with an argument over the bare form' do
      out = probe(<<~RUBY)
        module Lich; module Util; module Update
          def self.request(arg) = puts("UPDATE \#{arg.inspect}")
        end; end; end
        do_client(';l5u --announce')
      RUBY
      expect(out).to include('UPDATE "--announce"')
      expect(out).not_to include('UPDATE "--help"')
    end

    it 'prefers ;force <name> <args> over ;force <name>' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:start) { |*a| puts "START \#{a.inspect}" }
        do_client(';force foo bar')
      RUBY
      expect(out).to include('"foo", "bar"')
    end

    it 'keeps every built-in ahead of the script-name catch-all' do
      out = probe(<<~RUBY)
        Script.define_singleton_method(:start) { |*a| puts "START \#{a.inspect}" }
        Script.define_singleton_method(:running) { [] }
        do_client(';list')
      RUBY
      expect(out).not_to include('START')
    end
  end
end
