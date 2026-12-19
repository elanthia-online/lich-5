# frozen_string_literal: true

require_relative '../../spec_helper'
require 'tmpdir'
require 'fileutils'
require 'sqlite3'

require_relative '../../support/lich_sqlite'

# Script.db and Script.open_file('db3') hand a script the connection to its own
# DATA_DIR/<name>.db3. The core alias script uses that connection from its own
# thread and from its upstream hook, and every character's Lich opens the same
# file, so the connection has to be the serialized, interrupt-deferring kind
# that Lich.open_sqlite_db returns (#2269). Real files and real locks here: a
# stubbed SQLite3 would not show whether a locked file is waited for.
RSpec.describe 'Script.db and Script.open_file' do
  let(:script_class) { Lich::Common::Script }
  let(:messages) { [] }

  before(:context) do
    require_relative '../../../lib/common/script'
  end

  after(:context) do
    %i[SubScript ExecScript WizardScript Script Scripting TRUSTED_SCRIPT_BINDING].each do |const_name|
      Lich::Common.send(:remove_const, const_name) if Lich::Common.const_defined?(const_name, false)
    end
    $LOADED_FEATURES.delete_if { |path| path.end_with?('/lib/common/script.rb') }
  end

  before do
    @dir = Dir.mktmpdir('lich-script-db')
    @opened = []
    stub_const('DATA_DIR', @dir)
    sink = messages
    script_class.define_singleton_method(:respond) { |*lines| sink.concat(lines) }
  end

  after do
    script_class.singleton_class.send(:remove_method, :respond)
    @opened.each { |db| db.close unless db.closed? }
    FileUtils.remove_entry(@dir)
  end

  def monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def running_as(name, klass = script_class)
    script = klass.allocate
    script.instance_variable_set(:@name, name)
    allow(script_class).to receive(:current).and_return(script)
    script
  end

  def track(db)
    @opened << db if db.respond_to?(:closed?)
    db
  end

  openers = {
    'Script.db'               => ->(klass) { klass.db },
    "Script.open_file('db3')" => ->(klass) { klass.open_file('db3') },
    "Script.open_file('DB3')" => ->(klass) { klass.open_file('DB3') }
  }

  openers.each do |label, opener|
    describe label do
      it "opens the calling script's own file in DATA_DIR" do
        running_as('alias')
        db = track(opener.call(script_class))
        db.execute('CREATE TABLE t (n INTEGER)')

        expect(File.exist?(File.join(@dir, 'alias.db3'))).to be true
        expect(messages).to be_empty
      end

      it 'turns path separators in the script name into underscores' do
        running_as('custom/sub\\thing')
        track(opener.call(script_class)).execute('CREATE TABLE t (n INTEGER)')

        expect(Dir.children(@dir)).to eq(['custom_sub_thing.db3'])
      end

      it 'returns a connection that several threads can share' do
        running_as('alias')
        db = track(opener.call(script_class))

        expect(db).to be_a(SQLite3::Database)
        expect(db).to be_a(Lich::SQLiteBusyWait::Connection)
        expect(db).to be_a(Lich::SQLiteBusyWait::SerializedDatabase)
      end

      it 'opens a new connection on each call' do
        running_as('alias')
        first = track(opener.call(script_class))
        second = track(opener.call(script_class))

        expect(second).not_to equal(first)
        first.close
        expect(second.closed?).to be false
      end

      it 'waits for a lock another connection holds instead of raising at once' do
        allow(Lich).to receive(:sqlite_busy_timeout_ms).and_return(3000)
        running_as('alias')
        db = track(opener.call(script_class))
        db.execute('CREATE TABLE t (n INTEGER)')
        holder = track(SQLite3::Database.new(File.join(@dir, 'alias.db3')))
        holder.execute('BEGIN IMMEDIATE')
        holder.execute('INSERT INTO t (n) VALUES (0)')
        started = monotonic
        releaser = Thread.new do
          sleep 0.3
          holder.execute('COMMIT')
          monotonic - started
        end

        db.execute('INSERT INTO t (n) VALUES (1)')
        waited = monotonic - started

        expect(waited).to be >= releaser.value
        expect(waited).to be < 2.5
        expect(db.get_first_value('SELECT count(*) FROM t')).to eq(2)
      end

      it 'raises SQLite3::BusyException once the busy timeout has passed' do
        allow(Lich).to receive(:sqlite_busy_timeout_ms).and_return(200)
        running_as('alias')
        db = track(opener.call(script_class))
        db.execute('CREATE TABLE t (n INTEGER)')
        holder = track(SQLite3::Database.new(File.join(@dir, 'alias.db3')))
        holder.execute('BEGIN IMMEDIATE')
        holder.execute('INSERT INTO t (n) VALUES (0)')
        started = monotonic

        expect { db.execute('INSERT INTO t (n) VALUES (1)') }.to raise_error(SQLite3::BusyException)
        expect(monotonic - started).to be >= 0.15
        holder.execute('ROLLBACK')
      end

      it 'raises at once, as it used to, after the script sets busy_timeout to 0' do
        running_as('alias')
        db = track(opener.call(script_class))
        db.execute('CREATE TABLE t (n INTEGER)')
        db.busy_timeout = 0
        holder = track(SQLite3::Database.new(File.join(@dir, 'alias.db3')))
        holder.execute('BEGIN IMMEDIATE')
        holder.execute('INSERT INTO t (n) VALUES (0)')
        started = monotonic

        expect { db.execute('INSERT INTO t (n) VALUES (1)') }.to raise_error(SQLite3::BusyException)
        expect(monotonic - started).to be < 1
        holder.execute('ROLLBACK')
      end

      # Like every shared connection it cannot be a backup destination; the
      # message must not name lich.db3 for a script's own file.
      it 'is refused as a SQLite3::Backup destination with a message that fits any shared connection' do
        running_as('alias')
        db = track(opener.call(script_class))
        source = track(SQLite3::Database.new(':memory:'))

        expect { SQLite3::Backup.new(db, 'main', source, 'main') }
          .to raise_error(ArgumentError, /\Aa shared connection cannot be a backup destination/)
      end

      it 'can be the source of a SQLite3::Backup' do
        running_as('alias')
        db = track(opener.call(script_class))
        db.execute('CREATE TABLE t (n INTEGER)')
        db.execute('INSERT INTO t (n) VALUES (7)')
        copy = track(SQLite3::Database.new(File.join(@dir, 'copy.db3')))
        backup = SQLite3::Backup.new(copy, 'main', db, 'main')
        begin
          backup.step(-1)
        ensure
          backup.finish
        end

        expect(copy.get_first_value('SELECT n FROM t')).to eq(7)
      end

      # The calls the core alias script makes on this connection.
      it 'supports the sqlite3 calls the alias script makes' do
        running_as('alias')
        db = track(opener.call(script_class))
        db.execute('CREATE TABLE IF NOT EXISTS global (trigger TEXT NOT NULL, target TEXT NOT NULL, UNIQUE(trigger));')
        db.execute('INSERT INTO global (trigger,target) VALUES(?,?);', ['zz', 'look'])
        db.execute('INSERT OR REPLACE INTO global (trigger,target) VALUES(?,?);', ['zz', 'look north'])
        rows = []
        db.execute('SELECT trigger,target FROM global;') { |row| rows << row }

        expect(rows).to eq([['zz', 'look north']])
        expect(db.get_first_value('SELECT target FROM global WHERE trigger=? COLLATE NOCASE;', 'ZZ')).to eq('look north')
        db.execute('DELETE FROM global WHERE trigger=?', ['zz'])
        expect(db.get_first_value('SELECT count(*) FROM global')).to eq(0)
        db.close
        expect(db.closed?).to be true
      end

      it 'can be used from a second thread while the first is inside a statement loop' do
        running_as('alias')
        db = track(opener.call(script_class))
        db.execute('CREATE TABLE t (n INTEGER)')
        3.times { |n| db.execute('INSERT INTO t (n) VALUES (?)', [n]) }
        seen = []
        db.execute('SELECT n FROM t ORDER BY n') do |row|
          seen << [row[0], Thread.new { db.get_first_value('SELECT count(*) FROM t') }.value]
        end

        expect(seen).to eq([[0, 3], [1, 3], [2, 3]])
      end
    end
  end

  describe 'callers that get no connection' do
    it 'Script.db refuses an exec script' do
      running_as('exec1', Lich::Common::ExecScript)

      expect(script_class.db).to be_nil
      expect(messages).to eq(['--- error: Script.db cannot be used by exec scripts'])
      expect(Dir.children(@dir)).to be_empty
    end

    it 'Script.db refuses a script named lich' do
      running_as('Lich')

      expect(script_class.db).to be_nil
      expect(messages).to eq(['--- error: Script.db cannot be used by a script named lich'])
      expect(Dir.children(@dir)).to be_empty
    end

    it 'Script.db refuses a caller that is not a script' do
      allow(script_class).to receive(:current).and_return(nil)

      expect(script_class.db).to be_nil
      expect(messages).to eq(['--- error: Script.db called by an unknown script'])
    end

    it "Script.open_file('db3') refuses an exec script, lich and entry" do
      running_as('exec1', Lich::Common::ExecScript)
      expect(script_class.open_file('db3')).to be_nil
      running_as('lich')
      expect(script_class.open_file('db3')).to be_nil
      running_as('entry')
      expect(script_class.open_file('db3')).to be_nil

      expect(messages).to eq([
                               '--- error: Script.open_file cannot be used by exec scripts',
                               '--- error: Script.open_file cannot be used by a script named lich',
                               '--- error: Script.open_file cannot be used by a script named entry'
                             ])
      expect(Dir.children(@dir)).to be_empty
    end
  end

  describe 'Script.open_file with another extension' do
    it 'still returns a File opened with the given mode' do
      running_as('notes')
      file = script_class.open_file('txt', 'w')
      file.write('hello')
      file.close

      expect(file).to be_a(File)
      expect(File.read(File.join(@dir, 'notes.txt'))).to eq('hello')
    end
  end
end
