# frozen_string_literal: true

require 'timeout'
require 'tmpdir'
require 'fileutils'
require 'sqlite3'
require 'sequel'
require 'rbconfig'

require_relative '../../../support/lich_sqlite'
require_relative '../../../support/settings_db'

require_relative '../../../../lib/common/settings/database_adapter'

RSpec.describe Lich::Common::DatabaseAdapter do
  let(:tmp_dir) { Dir.mktmpdir('settings-db-adapter-spec') }

  after do
    db = @adapter&.instance_variable_get(:@db)
    db&.disconnect
    @adapter&.instance_variable_get(:@version_db)&.close
    FileUtils.remove_entry(tmp_dir) if Dir.exist?(tmp_dir)
  end

  it 'opens settings storage with the core sqlite lock-wait handling' do
    @adapter = described_class.new(tmp_dir, :script_auto_settings)
    db = @adapter.instance_variable_get(:@db)

    expect(db.synchronize { |conn| conn }).to be_a(Lich::SQLiteBusyWait::Connection)
  end

  describe '#update_settings' do
    let(:messages) { [] }
    let(:db_file) { File.join(tmp_dir, 'lich.db3') }

    before do
      captured = messages
      stub_const('Lich::Messaging', Module.new { define_singleton_method(:msg) { |kind, text| captured << [kind, text] } })
      allow(Lich).to receive(:log)
    end

    # The production table, as Lich.init_db creates it before Settings loads.
    def create_production_table
      db = SQLite3::Database.new(db_file)
      db.execute('CREATE TABLE IF NOT EXISTS script_auto_settings (script TEXT NOT NULL, scope TEXT, hash BLOB, PRIMARY KEY(script, scope));')
    ensure
      db&.close
    end

    def stored_row(script, scope)
      db = SQLite3::Database.new(db_file)
      blob = db.get_first_value('SELECT hash FROM script_auto_settings WHERE script = ? AND scope = ?', [script, scope])
      blob ? Marshal.load(blob) : nil
    ensure
      db&.close
    end

    context 'with the production table' do
      before do
        create_production_table
        @adapter = described_class.new(tmp_dir, :script_auto_settings)
      end

      it 'yields an empty Hash when the row does not exist yet and stores what the block returns' do
        yielded = nil
        result = @adapter.update_settings('go2', 'DR') { |fresh| yielded = fresh.dup; fresh.merge('a' => 1) }

        expect(yielded).to eq({})
        expect(result).to eq('a' => 1)
        expect(stored_row('go2', 'DR')).to eq('a' => 1)
      end

      it 'yields the row as stored by another connection, not a copy this adapter read earlier' do
        @adapter.save_settings('go2', { 'mine' => 1 }, 'DR')
        other = described_class.new(tmp_dir, :script_auto_settings)
        other.save_settings('go2', { 'mine' => 1, 'theirs' => 2 }, 'DR')
        other.instance_variable_get(:@db).disconnect

        result = @adapter.update_settings('go2', 'DR') { |fresh| fresh.merge('new' => 3) }

        expect(result).to eq('mine' => 1, 'theirs' => 2, 'new' => 3)
        expect(stored_row('go2', 'DR')).to eq('mine' => 1, 'theirs' => 2, 'new' => 3)
      end

      it 'only touches the requested (script, scope) row' do
        @adapter.save_settings('go2', { 'game' => 1 }, 'DR')
        @adapter.save_settings('go2', { 'char' => 1 }, 'DR:Alpha')

        @adapter.update_settings('go2', 'DR') { |fresh| fresh.merge('game2' => 2) }

        expect(stored_row('go2', 'DR:Alpha')).to eq('char' => 1)
      end

      it 'stores nothing when the block returns nil' do
        @adapter.save_settings('go2', { 'keep' => 1 }, 'DR')

        expect(@adapter.update_settings('go2', 'DR') { |_fresh| nil }).to be_nil
        expect(stored_row('go2', 'DR')).to eq('keep' => 1)
      end

      it 'stores false as a value (only a nil row aborts)' do
        result = @adapter.update_settings('go2', 'DR') { |fresh| fresh['off'] = false; fresh }

        expect(result).to eq('off' => false)
        expect(stored_row('go2', 'DR')).to eq('off' => false)
      end

      it 'refuses a block result that is not a Hash and reports it' do
        @adapter.save_settings('go2', { 'keep' => 1 }, 'DR')

        expect(@adapter.update_settings('go2', 'DR') { |_fresh| [1, 2] }).to be_nil
        expect(stored_row('go2', 'DR')).to eq('keep' => 1)
        expect(messages).to include(['error', a_string_including('settings must be a Hash, got Array')])
      end

      it 'refuses a row that cannot be serialized and reports it' do
        expect(@adapter.update_settings('go2', 'DR') { |fresh| fresh.merge('io' => $stdout) }).to be_nil
        expect(stored_row('go2', 'DR')).to be_nil
        expect(messages).to include(['error', a_string_including('failed to serialize settings')])
      end

      describe 'on_stored' do
        it 'is called once with the stored row, after the row is committed' do
          @adapter.save_settings('go2', { 'keep' => 1 }, 'DR')
          calls = []

          result = @adapter.update_settings('go2', 'DR', on_stored: ->(row) { calls << [row, stored_row('go2', 'DR')] }) { |fresh| fresh.merge('new' => 2) }

          expect(calls.size).to eq(1)
          expect(calls.first[0]).to equal(result)
          expect(calls.first[1]).to eq('keep' => 1, 'new' => 2)
        end

        it 'is not called when nothing is stored' do
          @adapter.save_settings('go2', { 'keep' => 1 }, 'DR')
          calls = []

          expect(@adapter.update_settings('go2', 'DR', on_stored: ->(row) { calls << row }) { |_fresh| nil }).to be_nil
          expect(@adapter.update_settings('go2', 'DR', on_stored: ->(row) { calls << row }) { |_fresh| [1] }).to be_nil
          expect(calls).to be_empty
        end

        it 'still runs when Thread#kill lands while the store is in progress, and the kill takes effect after it' do
          committed = Queue.new
          seen = nil
          allow(@adapter).to receive(:store_if_unchanged).and_wrap_original do |original, *args|
            result = original.call(*args)
            committed << true
            # Thread#kill arrives here, between the commit and on_stored. The
            # kill is held back, so this runs in full: 0.6 s gives the main
            # thread room to send it in time on a slow runner (0.3 s did not).
            sleep 0.6
            result
          end

          writer = Thread.new do
            Thread.current.report_on_exception = false
            @adapter.update_settings('go2', 'DR', on_stored: ->(row) { seen = row }) { |fresh| fresh.merge('k' => 1) }
            :returned
          end
          committed.pop(timeout: 2)
          writer.kill

          expect(writer.join(2)).to eq(writer)
          expect(writer.value).to be_nil # killed: it never returned
          expect(stored_row('go2', 'DR')).to eq('k' => 1)
          expect(seen).to eq('k' => 1)
        end

        it 'does not hold back Thread#kill while the block builds the row' do
          building = Queue.new
          seen = nil
          writer = Thread.new do
            Thread.current.report_on_exception = false
            @adapter.update_settings('go2', 'DR', on_stored: ->(row) { seen = row }) do |fresh|
              building << true
              sleep 5
              fresh.merge('k' => 1)
            end
          end
          building.pop(timeout: 2)
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          writer.kill

          expect(writer.join(2)).to eq(writer)
          expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 2
          expect(stored_row('go2', 'DR')).to be_nil
          expect(seen).to be_nil
        end
      end

      it 're-raises an ArgumentError from the block as itself, not as a database error' do
        @adapter.save_settings('go2', { 'keep' => 1 }, 'DR')

        expect {
          @adapter.update_settings('go2', 'DR') { |_fresh| raise ArgumentError, 'bad arg' }
        }.to raise_error(ArgumentError, 'bad arg')
        expect(stored_row('go2', 'DR')).to eq('keep' => 1)
        expect(messages).to be_empty
      end

      it 'stores nothing and re-raises when the block raises' do
        @adapter.save_settings('go2', { 'keep' => 1 }, 'DR')

        expect {
          @adapter.update_settings('go2', 'DR') { |_fresh| raise KeyError, 'boom' }
        }.to raise_error(KeyError, 'boom')
        expect(stored_row('go2', 'DR')).to eq('keep' => 1)
        expect(@adapter.update_settings('go2', 'DR') { |fresh| fresh.merge('after' => 2) }).to eq('keep' => 1, 'after' => 2)
      end

      context 'when the stored row cannot be read' do
        def store_raw(bytes)
          db = SQLite3::Database.new(db_file)
          db.execute('INSERT OR REPLACE INTO script_auto_settings (script, scope, hash) VALUES (?, ?, ?)', ['go2', 'DR', SQLite3::Blob.new(bytes)])
        ensure
          db&.close
        end

        def raw_row
          db = SQLite3::Database.new(db_file)
          db.get_first_value('SELECT hash FROM script_auto_settings WHERE script = ? AND scope = ?', %w[go2 DR])
        ensure
          db&.close
        end

        it 'leaves a truncated row untouched and raises like a read does' do
          store_raw("\x04\x08")
          yielded = false

          expect { @adapter.update_settings('go2', 'DR') { |fresh| yielded = true; fresh } }.to raise_error(ArgumentError, /marshal data too short/)
          expect { @adapter.get_settings('go2', 'DR') }.to raise_error(ArgumentError, /marshal data too short/)
          expect(yielded).to be(false)
          expect(raw_row.b).to eq("\x04\x08".b)
          expect(messages).to include(['error', a_string_including('settings for go2 (DR) cannot be read (ArgumentError: marshal data too short); nothing was saved')])
        end

        it 'leaves a NULL row untouched and reports it before raising' do
          db = SQLite3::Database.new(db_file)
          db.execute("INSERT OR REPLACE INTO script_auto_settings (script, scope, hash) VALUES ('go2', 'DR', NULL)")
          db.close
          stored = nil

          expect { @adapter.update_settings('go2', 'DR', on_stored: ->(row) { stored = row }) { |fresh| fresh } }.to raise_error(TypeError)
          expect(raw_row).to be_nil
          expect(stored).to be_nil
          expect(messages).to include(['error', a_string_including('settings for go2 (DR) cannot be read (TypeError')])
          expect(Lich).to have_received(:log).with(a_string_including('settings for go2 (DR) cannot be read'))
        end

        it 'leaves a row holding a class this process lacks untouched and reports it before raising' do
          store_raw("\x04\bo:\x18NoSuchSettingsClass\x00".b)

          expect { @adapter.update_settings('go2', 'DR') { |fresh| fresh } }.to raise_error(ArgumentError, /NoSuchSettingsClass/)
          expect(raw_row.b).to eq("\x04\bo:\x18NoSuchSettingsClass\x00".b)
          expect(messages).to include(['error', a_string_including('cannot be read (ArgumentError: undefined class/module NoSuchSettingsClass)')])
        end

        it 'leaves a row in a foreign format untouched and raises like a read does' do
          store_raw('not marshal')

          expect { @adapter.update_settings('go2', 'DR') { |fresh| fresh } }.to raise_error(TypeError)
          expect { @adapter.get_settings('go2', 'DR') }.to raise_error(TypeError)
          expect(raw_row).to eq('not marshal')
          expect(messages).to include(['error', a_string_including('settings for go2 (DR) cannot be read (TypeError')])
        end

        it 'updates a row whose bytes were stored as TEXT, comparing them as bytes' do
          db = SQLite3::Database.new(db_file)
          db.execute('INSERT OR REPLACE INTO script_auto_settings (script, scope, hash) VALUES (?, ?, ?)',
                     ['go2', 'DR', Marshal.dump({ 'old' => 1 }).force_encoding(Encoding::UTF_8)])
          expect(db.get_first_value("SELECT typeof(hash) FROM script_auto_settings WHERE script = 'go2'")).to eq('text')
          db.close

          expect(@adapter.update_settings('go2', 'DR') { |fresh| fresh.merge('new' => 2) }).to eq('old' => 1, 'new' => 2)
          expect(stored_row('go2', 'DR')).to eq('old' => 1, 'new' => 2)
        end
      end

      context 'when another writer changes the row' do
        # Commits through a separate raw connection, as another Lich process does.
        def commit_from_other_connection(sql, binds = [])
          db = SQLite3::Database.new(db_file)
          db.busy_timeout(200)
          db.execute(sql, binds)
        ensure
          db&.close
        end

        def put_row(script, scope, hash)
          commit_from_other_connection('INSERT OR REPLACE INTO script_auto_settings (script, scope, hash) VALUES (?, ?, ?)',
                                       [script, scope, SQLite3::Blob.new(Marshal.dump(hash))])
        end

        it 'does not hold the write lock while the block runs, so other writers are not held up' do
          observed = nil
          @adapter.update_settings('go2', 'DR') do |fresh|
            probe = SQLite3::Database.new(db_file)
            probe.busy_timeout(200)
            begin
              probe.execute('BEGIN IMMEDIATE')
              observed = :acquired
              probe.execute('ROLLBACK')
            rescue SQLite3::BusyException
              observed = :busy
            ensure
              probe.close
            end
            fresh.merge('a' => 1)
          end

          expect(observed).to eq(:acquired)
          expect(stored_row('go2', 'DR')).to eq('a' => 1)
        end

        it 'does not stall other threads of this process while the block runs' do
          # The other writer is a thread of this process on its own connection,
          # as when another script writes lich.db3. A wait inside SQLite keeps
          # the GVL, so if the write lock were held here, that thread would hold
          # up the whole process until its busy timeout ran out and then fail.
          writer_result = nil
          @adapter.update_settings('go2', 'DR') do |fresh|
            writer = Thread.new do
              db = SQLite3::Database.new(db_file)
              db.busy_timeout(1000)
              db.execute('INSERT OR REPLACE INTO script_auto_settings (script, scope, hash) VALUES (?, ?, ?)',
                         ['other', 'DR', SQLite3::Blob.new(Marshal.dump({ 'b' => 2 }))])
              writer_result = :stored
            rescue SQLite3::BusyException
              writer_result = :busy
            ensure
              db&.close
            end
            writer.join
            fresh.merge('a' => 1)
          end

          expect(writer_result).to eq(:stored)
          expect(stored_row('other', 'DR')).to eq('b' => 2)
          expect(stored_row('go2', 'DR')).to eq('a' => 1)
        end

        it 'holds no SQLite lock whenever Ruby code runs, so a thread switch cannot leave one held' do
          # A thread can be switched out wherever Ruby code runs. If it held a
          # lock there, a writer that waits inside SQLite (Lich.db keeps the
          # GVL while it waits) would stall the process until its busy timeout.
          # Every C method returning into Ruby is such a point: probe there.
          @adapter.save_settings('go2', { 'mine' => 1 }, 'DR')
          @adapter.update_settings('go2', 'DR') { |fresh| fresh } # connect before tracing
          probe = SQLite3::Database.new(db_file)
          probe.busy_timeout(0)
          me = Thread.current
          held = []
          trace = TracePoint.new(:c_return) do |tp|
            next unless Thread.current.equal?(me)

            begin
              probe.execute('BEGIN EXCLUSIVE')
              probe.execute('ROLLBACK')
            rescue SQLite3::BusyException
              held << "#{tp.defined_class}##{tp.method_id}"
            end
          end

          trace.enable { @adapter.update_settings('go2', 'DR') { |fresh| fresh.merge('new' => 2) } }
          trace.enable { @adapter.update_settings('fresh-row', 'DR') { |fresh| fresh.merge('first' => 1) } }

          expect(held).to be_empty
          expect(stored_row('go2', 'DR')).to eq('mine' => 1, 'new' => 2)
          expect(stored_row('fresh-row', 'DR')).to eq('first' => 1)
        ensure
          probe&.close
        end

        it 'reads the row again and calls the block again when it changed during the block' do
          @adapter.save_settings('go2', { 'mine' => 1 }, 'DR')
          seen = []

          result = @adapter.update_settings('go2', 'DR') do |fresh|
            seen << fresh.dup
            put_row('go2', 'DR', fresh.merge('theirs' => 2)) if seen.size == 1
            fresh.merge('new' => 3)
          end

          expect(seen).to eq([{ 'mine' => 1 }, { 'mine' => 1, 'theirs' => 2 }])
          expect(result).to eq('mine' => 1, 'theirs' => 2, 'new' => 3)
          expect(stored_row('go2', 'DR')).to eq('mine' => 1, 'theirs' => 2, 'new' => 3)
        end

        it 'keeps the other writer\'s row when it creates a row that was missing when read' do
          seen = []

          result = @adapter.update_settings('go2', 'DR') do |fresh|
            seen << fresh.dup
            put_row('go2', 'DR', { 'theirs' => 2 }) if seen.size == 1
            fresh.merge('new' => 3)
          end

          expect(seen).to eq([{}, { 'theirs' => 2 }])
          expect(result).to eq('theirs' => 2, 'new' => 3)
          expect(stored_row('go2', 'DR')).to eq('theirs' => 2, 'new' => 3)
        end

        it 'still stores the row when another writer wrote identical bytes in between' do
          @adapter.save_settings('go2', { 'same' => 1 }, 'DR')
          calls = 0

          result = @adapter.update_settings('go2', 'DR') do |fresh|
            calls += 1
            put_row('go2', 'DR', { 'same' => 1 }) if calls == 1
            fresh.merge('new' => 2)
          end

          expect(calls).to eq(1)
          expect(result).to eq('same' => 1, 'new' => 2)
        end

        it 'gives up once the busy timeout has passed while the row changes every time, and reports it' do
          allow(Lich).to receive(:sqlite_busy_timeout_ms).and_return(200)
          calls = 0
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

          result = @adapter.update_settings('go2', 'DR') do |fresh|
            calls += 1
            put_row('go2', 'DR', { 'theirs' => calls })
            fresh.merge('mine' => calls)
          end
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

          expect(result).to be_nil
          expect(elapsed).to be >= 0.2
          expect(elapsed).to be < 2
          expect(calls).to be >= described_class::MIN_UPDATE_ATTEMPTS
          expect(stored_row('go2', 'DR')).to eq('theirs' => calls)
          expect(messages).to include(['error', a_string_including("kept changing, gave up after #{calls} attempts")])
        end

        it 'stops at MIN_UPDATE_ATTEMPTS when slow attempts use up the busy timeout first' do
          allow(Lich).to receive(:sqlite_busy_timeout_ms).and_return(200)
          calls = 0

          result = @adapter.update_settings('go2', 'DR') do |fresh|
            calls += 1
            sleep 0.08
            put_row('go2', 'DR', { 'theirs' => calls })
            fresh.merge('mine' => calls)
          end

          expect(result).to be_nil
          expect(calls).to eq(described_class::MIN_UPDATE_ATTEMPTS)
          expect(stored_row('go2', 'DR')).to eq('theirs' => calls)
          expect(messages).to include(['error', a_string_including("gave up after #{calls} attempts")])
        end

        it 'keeps trying past 20 attempts while within the busy timeout' do
          allow(Lich).to receive(:sqlite_busy_timeout_ms).and_return(60_000)
          calls = 0

          result = @adapter.update_settings('go2', 'DR') do |fresh|
            calls += 1
            put_row('go2', 'DR', fresh.merge('theirs' => calls)) if calls <= 30
            fresh.merge('mine' => calls)
          end

          expect(calls).to eq(31)
          expect(result).to eq('theirs' => 30, 'mine' => 31)
          expect(stored_row('go2', 'DR')).to eq('theirs' => 30, 'mine' => 31)
          expect(messages).to be_empty
        end

        it 'still tries MIN_UPDATE_ATTEMPTS times when the busy timeout is zero' do
          allow(Lich).to receive(:sqlite_busy_timeout_ms).and_return(0)
          calls = 0

          result = @adapter.update_settings('go2', 'DR') do |fresh|
            calls += 1
            put_row('go2', 'DR', { 'theirs' => calls })
            fresh.merge('mine' => calls)
          end

          expect(result).to be_nil
          expect(calls).to eq(described_class::MIN_UPDATE_ATTEMPTS)
          expect(messages).to include(['error', a_string_including('gave up after 3 attempts')])
        end
      end

      it 'reports a lock it cannot get within the busy timeout and stores nothing' do
        db = @adapter.instance_variable_get(:@db)
        db.run('PRAGMA busy_timeout = 100')
        @adapter.save_settings('go2', { 'keep' => 1 }, 'DR')
        blocker = SQLite3::Database.new(db_file)
        blocker.execute('BEGIN IMMEDIATE')

        result = @adapter.update_settings('go2', 'DR') { |fresh| fresh.merge('a' => 1) }
        blocker.execute('ROLLBACK')

        expect(result).to be_nil
        expect(stored_row('go2', 'DR')).to eq('keep' => 1)
        expect(messages).to include(['error', a_string_including('Database error while saving settings')])
      ensure
        blocker&.close
      end

      it 'reports a Sequel error that is not a database error (a full connection pool) and returns nil' do
        allow(@adapter.instance_variable_get(:@db)).to receive(:synchronize).and_raise(Sequel::PoolTimeout, 'timeout: 5.0')
        yielded = false

        expect(@adapter.update_settings('go2', 'DR') { |fresh| yielded = true; fresh }).to be_nil
        expect(yielded).to be(false)
        expect(messages).to include(['error', a_string_including('Database error while saving settings')])
      end
    end

    it 'reports a database error and returns nil instead of raising' do
      # The adapter's own table has no (script, scope) key, so the upsert fails.
      @adapter = described_class.new(tmp_dir, :script_auto_settings)

      expect(@adapter.update_settings('go2', 'DR') { |fresh| fresh.merge('a' => 1) }).to be_nil
      expect(stored_row('go2', 'DR')).to be_nil
      expect(messages).to include(['error', a_string_including('Database error while saving settings')])
    end
  end

  describe '#data_version' do
    let(:db_file) { File.join(tmp_dir, 'lich.db3') }

    before do
      # The production table, as Lich.init_db creates it before Settings loads.
      other_connection { |db| db.execute('CREATE TABLE script_auto_settings (script TEXT NOT NULL, scope TEXT, hash BLOB, PRIMARY KEY(script, scope));') }
      @adapter = described_class.new(tmp_dir, :script_auto_settings)
    end

    # Another Lich process: its own connection to the same file.
    def other_connection
      db = SQLite3::Database.new(db_file)
      yield db
    ensure
      db&.close
    end

    def commit_elsewhere(hash = { 'k' => rand })
      other_connection do |db|
        db.execute('INSERT OR REPLACE INTO script_auto_settings (script, scope, hash) VALUES (?, ?, ?)',
                   ['go2', 'DR', SQLite3::Blob.new(Marshal.dump(hash))])
      end
    end

    it 'returns an Integer that stays the same while nothing is committed' do
      first = @adapter.data_version

      expect(first).to be_a(Integer)
      expect(Array.new(5) { @adapter.data_version }).to all(eq(first))
      @adapter.get_settings('go2', 'DR') # a read is not a commit
      expect(@adapter.data_version).to eq(first)
    end

    it 'changes when another connection commits' do
      before = @adapter.data_version

      commit_elsewhere

      expect(@adapter.data_version).not_to eq(before)
    end

    it 'changes when this adapter itself saves, through any of its connections' do
      before = @adapter.data_version
      @adapter.save_settings('go2', { 'a' => 1 }, 'DR')
      after_save = @adapter.data_version
      Thread.new { @adapter.update_settings('go2', 'DR') { |row| row.merge('b' => 2) } }.join

      expect(after_save).not_to eq(before)
      expect(@adapter.data_version).not_to eq(after_save)
    end

    it 'does not change for a transaction another connection rolled back' do
      before = @adapter.data_version
      other_connection do |db|
        db.execute('BEGIN IMMEDIATE')
        db.execute("INSERT INTO script_auto_settings (script, scope, hash) VALUES ('go2', 'DR', x'00')")
        expect(@adapter.data_version).to eq(before) # still uncommitted
        db.execute('ROLLBACK')
      end

      expect(@adapter.data_version).to eq(before)
    end

    it 'returns nil at once, without waiting for the busy timeout, while another connection holds the exclusive lock' do
      before = @adapter.data_version
      other_connection do |db|
        db.execute('BEGIN EXCLUSIVE')
        db.execute("INSERT INTO script_auto_settings (script, scope, hash) VALUES ('go2', 'DR', x'00')")
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        expect(@adapter.data_version).to be_nil
        expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1.0
        db.execute('COMMIT')
      end

      expect(@adapter.data_version).to be_a(Integer).and(satisfy { |v| v != before })
    end

    it 'holds no lock once it returns, so another connection can take the exclusive lock at once' do
      @adapter.data_version

      other_connection do |db|
        db.busy_timeout(0)
        expect { db.execute('BEGIN EXCLUSIVE') }.not_to raise_error
        db.execute('ROLLBACK')
      end
    end

    it 'answers every thread when called from several threads at once' do
      results = Queue.new
      threads = Array.new(8) { Thread.new { 50.times { results << @adapter.data_version } } }
      committer = Thread.new { 10.times { commit_elsewhere } }
      (threads + [committer]).each(&:join)

      values = Array.new(results.size) { results.pop }
      expect(values.size).to eq(400)
      expect(values).to all(be_a(Integer).or(be_nil))
      expect(values.compact).not_to be_empty
    end

    context 'when the database cannot be opened for the check' do
      before do
        allow(Lich).to receive(:log)
        @adapter.data_version # opens the version connection
        @adapter.send(:close_version_connection, @adapter.instance_variable_get(:@version_db))
        allow(SQLite3::Database).to receive(:new).and_call_original
        allow(SQLite3::Database).to receive(:new).with(db_file).and_raise(SQLite3::CantOpenException, 'unable to open database file')
      end

      it 'returns nil and logs the problem once, however often it is asked' do
        expect(Array.new(3) { @adapter.data_version }).to eq([nil, nil, nil])
        expect(Lich).to have_received(:log).with(a_string_including('cannot tell whether settings changed', 'SQLite3::CantOpenException')).once
      end

      it 'recovers once the database can be opened again' do
        expect(@adapter.data_version).to be_nil
        allow(SQLite3::Database).to receive(:new).with(db_file).and_call_original

        expect(@adapter.data_version).to be_a(Integer)
      end
    end

    it 'reopens its connection after a failed check instead of reusing a broken one' do
      allow(Lich).to receive(:log)
      @adapter.data_version
      broken = @adapter.instance_variable_get(:@version_db)
      allow(broken).to receive(:execute_batch2).and_raise(SQLite3::IOException, 'disk I/O error')

      expect(@adapter.data_version).to be_nil
      expect(broken).to be_closed
      expect(@adapter.data_version).to be_a(Integer)
      expect(@adapter.instance_variable_get(:@version_db)).not_to equal(broken)
    end

    it 'never repeats or goes back to a value it returned before its connection was reopened' do
      allow(Lich).to receive(:log)
      @adapter.data_version # opens the version connection
      3.times { commit_elsewhere }
      before_reopen = @adapter.data_version
      broken = @adapter.instance_variable_get(:@version_db)
      allow(broken).to receive(:execute_batch2).and_raise(SQLite3::IOException, 'disk I/O error')
      expect(@adapter.data_version).to be_nil

      after_reopen = @adapter.data_version
      unchanged = @adapter.data_version
      commit_elsewhere
      later = @adapter.data_version

      expect(after_reopen).to be > before_reopen
      expect(unchanged).to eq(after_reopen)
      expect(later).to be > after_reopen
    end

    it 'sets the new offset before another thread can see a reopened connection' do
      allow(Lich).to receive(:log)
      @adapter.data_version # opens the version connection
      old_db = @adapter.instance_variable_get(:@version_db)
      old_base = @adapter.instance_variable_get(:@version_base)
      allow(old_db).to receive(:execute_batch2).and_raise(SQLite3::IOException, 'disk I/O error')
      expect(@adapter.data_version).to be_nil # closes it

      # Another thread could run, or this one be interrupted, between any two
      # lines. Record the offset it would read at every line at which the new
      # connection is already visible.
      seen = []
      adapter_file = @adapter.method(:data_version).source_location.first
      trace = TracePoint.new(:line) do |tp|
        next unless tp.path == adapter_file

        db = @adapter.instance_variable_get(:@version_db)
        seen << @adapter.instance_variable_get(:@version_base) if db && !db.equal?(old_db)
      end
      trace.enable { expect(@adapter.data_version).to be_a(Integer) }

      expect(seen).not_to be_empty
      expect(seen).to all(be > old_base)
    end

    it 'answers a thread that asks now and then while another thread asks in a tight loop' do
      @adapter.data_version
      stop = false
      looper = Thread.new { @adapter.data_version until stop }
      latencies = []
      occasional = Thread.new do
        10.times do
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          @adapter.data_version
          latencies << (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
          sleep 0.01
        end
      end
      finished = occasional.join(5)
      stop = true
      looper.join
      occasional.join

      # Ten answers inside join(5) is the claim (a starved caller would not get
      # them); the largest wait only has to stay well short of starvation,
      # not within a few GVL hand-offs on a loaded runner. The looper is
      # stopped before checking, so a failure leaves no thread spinning.
      expect(finished).to equal(occasional)
      expect(latencies.size).to eq(10)
      expect(latencies.max).to be < 2.0
    end

    it 'takes no Ruby lock to answer once its connection is open, so it never waits behind another thread' do
      first = @adapter.data_version
      locked = Queue.new
      release = Queue.new
      holder = Thread.new do
        @adapter.instance_variable_get(:@version_mutex).synchronize do
          locked << true
          release.pop
        end
      end
      locked.pop

      answer = nil
      asker = Thread.new { answer = @adapter.data_version }
      finished = asker.join(2)
      release << true
      holder.join
      asker.join

      expect(finished).to eq(asker)
      expect(answer).to eq(first)
    end

    describe 'sharing the version connection between threads (#2254)' do
      # On Windows, SQLite's own sleeps inside a call (winLock's retry of a
      # lock another process holds, the C busy timeout) go through Ruby's
      # rb_w32_Sleep, which releases the GVL while SQLite holds the
      # connection's mutex. A second thread entering the same connection then
      # blocks on that mutex with the GVL held, and the process deadlocks.
      # That sleep can't be produced on Linux, so this probe stands in for
      # it: it sits below the connection's own wrappers, right above the C
      # method, and sleeps (releasing the GVL) on every call made on a
      # connection that opted in.
      probe = Module.new do
        define_method(:exec_batch) do |*args|
          tracker = instance_variable_get(:@lich_spec_inside_c)
          return super(*args) unless tracker

          tracker.call(:enter)
          begin
            sleep(instance_variable_get(:@lich_spec_sleep) || 0.005)
            result = super(*args)
            tracker.call(:returned) # not reached if the call raised or was unwound by a kill
            result
          ensure
            tracker.call(:leave)
          end
        end
        private :exec_batch
      end
      SQLite3::Database.prepend(probe) unless SQLite3::Database < probe

      it 'defers a kill that arrives during the call until the call has returned' do
        @adapter.data_version # opens the version connection
        db = @adapter.instance_variable_get(:@version_db)
        in_call = Queue.new
        events = Queue.new
        db.instance_variable_set(:@lich_spec_sleep, 0.2)
        db.instance_variable_set(:@lich_spec_inside_c, lambda do |event|
          events << event
          in_call << true if event == :enter
        end)

        reader = Thread.new { @adapter.data_version }
        in_call.pop
        reader.kill
        reader.join(5)
        db.remove_instance_variable(:@lich_spec_inside_c)

        expect(reader).not_to be_alive
        # The kill did not unwind through the C call (it would leave SQLite's
        # connection mutex locked); it landed once the call had returned.
        expect(Array.new(events.size) { events.pop }).to eq(%i[enter returned leave])
        expect(Thread.new { @adapter.data_version }.join(5).value).to be_a(Integer)
      end

      it 'lets only one thread at a time into a sqlite3 call, even when the call releases the GVL partway through' do
        @adapter.data_version # opens the version connection
        db = @adapter.instance_variable_get(:@version_db)
        count_lock = Mutex.new
        inside = 0
        most_inside = 0
        db.instance_variable_set(:@lich_spec_inside_c, lambda do |event|
          next if event == :returned

          count_lock.synchronize do
            inside += (event == :enter ? 1 : -1)
            most_inside = [most_inside, inside].max
          end
        end)

        results = Queue.new
        threads = Array.new(4) { Thread.new { 10.times { results << @adapter.data_version } } }
        threads.each(&:join)

        expect(results.size).to eq(40)
        expect(Array.new(results.size) { results.pop }).to all(be_a(Integer))
        expect(most_inside).to eq(1)
      ensure
        db&.remove_instance_variable(:@lich_spec_inside_c) if db&.instance_variable_defined?(:@lich_spec_inside_c)
      end

      it 'waits for a call in progress before closing the connection under it' do
        @adapter.data_version # opens the version connection
        db = @adapter.instance_variable_get(:@version_db)
        in_call = Queue.new
        events = Queue.new
        db.instance_variable_set(:@lich_spec_sleep, 0.2)
        db.instance_variable_set(:@lich_spec_inside_c, lambda do |event|
          events << event
          in_call << true if event == :enter
        end)

        reader = Thread.new { @adapter.data_version }
        in_call.pop
        db.remove_instance_variable(:@lich_spec_inside_c)
        closed = @adapter.send(:close_version_connection, db)
        answer = reader.value

        expect(closed).to be(true)
        expect(db).to be_closed
        # The reader's call ran to the end on the open connection; only then
        # was it closed. Its value is discarded because the connection was
        # replaced meanwhile.
        expect(Array.new(events.size) { events.pop }).to eq(%i[enter returned leave])
        expect(answer).to be_nil
      end
    end

    it 'lets update_settings keep a kill held back until on_stored has returned, when on_stored waits for the version connection' do
      @adapter.data_version # opens the version connection
      lock = @adapter.instance_variable_get(:@version_call_lock)
      release = Queue.new
      holder = Thread.new { lock.synchronize { release.pop } } # another thread inside the pragma
      Timeout.timeout(5) { Thread.pass until holder.status == 'sleep' }
      in_on_stored = Queue.new
      on_stored_finished = false
      writer = Thread.new do
        @adapter.update_settings('go2', 'DR', on_stored: lambda do |_row|
          in_on_stored << true
          @adapter.data_version # what Settings' on_stored does (settings.rb cache_stored_row_for)
          on_stored_finished = true
        end) { |row| row.merge('k' => 1) }
      end
      writer.report_on_exception = false
      in_on_stored.pop
      Timeout.timeout(5) { Thread.pass until writer.status == 'sleep' }
      writer.kill # Script#kill while the writer waits inside on_stored
      release << true
      holder.join
      writer.join(5)

      expect(writer).not_to be_alive
      expect(on_stored_finished).to be(true)
      expect(@adapter.get_settings('go2', 'DR')).to eq('k' => 1)
    end

    describe 'closing the version connection' do
      before { @adapter.data_version } # opens the version connection

      it 'needs to be told which connection to close' do
        current = @adapter.instance_variable_get(:@version_db)

        expect { @adapter.send(:close_version_connection) }.to raise_error(ArgumentError)
        expect(current).not_to be_closed
        expect(@adapter.instance_variable_get(:@version_db)).to equal(current)
      end

      it 'closes the connection it is given while that is still the current one' do
        current = @adapter.instance_variable_get(:@version_db)

        expect(@adapter.send(:close_version_connection, current)).to be(true)
        expect(current).to be_closed
        expect(@adapter.instance_variable_get(:@version_db)).to be_nil
      end

      it 'leaves the current connection open when given one that was already replaced' do
        old = @adapter.instance_variable_get(:@version_db)
        @adapter.send(:close_version_connection, old)
        @adapter.data_version # opens a new one
        current = @adapter.instance_variable_get(:@version_db)

        expect(@adapter.send(:close_version_connection, old)).to be(false)
        expect(current).not_to be_closed
        expect(@adapter.instance_variable_get(:@version_db)).to equal(current)
        expect(@adapter.data_version).to be_a(Integer)
      end

      it 'counts a connection that failed to open (nil) as current only while none is open' do
        current = @adapter.instance_variable_get(:@version_db)

        expect(@adapter.send(:close_version_connection, nil)).to be(false)
        expect(current).not_to be_closed
        @adapter.send(:close_version_connection, current)
        expect(@adapter.send(:close_version_connection, nil)).to be(true)
      end
    end

    context 'when another thread replaces the connection during a check' do
      before do
        allow(Lich).to receive(:log)
        @adapter.data_version # opens the version connection
        3.times { commit_elsewhere }
        @old = @adapter.instance_variable_get(:@version_db)
      end

      # What another thread does when its own check fails: close the
      # connection, then open a new one with its next check.
      def replace_connection_from_another_thread
        value = nil
        Thread.new do
          @adapter.send(:close_version_connection, @old)
          value = @adapter.data_version
        end.join(2)
        value
      end

      # Another thread can't close the connection while a call on it is in
      # progress (the closing thread waits for @version_call_lock), but it
      # can replace it right after the call returns, before this thread's
      # identity check. Runs the replacement there, once, and returns a
      # proc that yields the value the other thread got.
      def replace_connection_after_the_call
        lock = @adapter.instance_variable_get(:@version_call_lock)
        replaced = nil
        done = false
        allow(lock).to receive(:synchronize).and_wrap_original do |original, &block|
          next original.call(&block) if done || Thread.current != Thread.main

          done = true
          begin
            original.call(&block)
          ensure
            replaced = replace_connection_from_another_thread
          end
        end
        -> { replaced }
      end

      it 'waits for the call before another thread can close the connection under it' do
        closer = nil
        allow(@old).to receive(:execute_batch2).and_wrap_original do |original, *args|
          closer = Thread.new { @adapter.send(:close_version_connection, @old) }
          # Wait (with a deadline; Timeout can't fire here, the lock defers
          # interrupts) until the closer has detached the connection and is
          # blocked on the call lock this thread holds.
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
          waiters = @adapter.instance_variable_get(:@version_call_lock).instance_variable_get(:@waiters)
          until !@adapter.instance_variable_get(:@version_db).equal?(@old) && !waiters.empty?
            raise 'closer did not detach the version connection and wait for the call lock' if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

            Thread.pass
          end
          expect(@old).not_to be_closed
          original.call(*args)
        end

        expect(@adapter.data_version).to be_nil # replaced before the identity check
        expect(closer.value).to be(true)
        expect(@old).to be_closed
      end

      it 'discards the value read on the replaced connection' do
        replaced_value = replace_connection_after_the_call

        expect(@adapter.data_version).to be_nil
        expect(replaced_value.call).to be_a(Integer)
        expect(@adapter.data_version).to eq(replaced_value.call)
        commit_elsewhere
        expect(@adapter.data_version).to be > replaced_value.call
      end

      it 'leaves the new connection open, and logs nothing, when the read fails on the replaced one' do
        allow(@old).to receive(:execute_batch2).and_raise(SQLite3::IOException, 'disk I/O error')
        replaced_value = replace_connection_after_the_call

        expect(@adapter.data_version).to be_nil
        current = @adapter.instance_variable_get(:@version_db)
        expect(current).not_to equal(@old)
        expect(current).not_to be_closed
        expect(@adapter.data_version).to eq(replaced_value.call)
        expect(Lich).not_to have_received(:log)
      end
    end
  end

  describe '#save_settings' do
    let(:messages) { [] }

    before do
      captured = messages
      allow(Lich).to receive(:log)
      stub_const('Lich::Messaging', Module.new { define_singleton_method(:msg) { |kind, text| captured << [kind, text] } })
    end

    it 'still refuses a non-Hash and returns false' do
      @adapter = described_class.new(tmp_dir, :script_auto_settings)

      expect(@adapter.save_settings('go2', [1], 'DR')).to be(false)
    end

    # update_settings reports these as database errors; save_settings must too.
    it 'reports a Sequel error that is not a database error (a full connection pool) as a database error' do
      @adapter = described_class.new(tmp_dir, :script_auto_settings)
      allow(@adapter.instance_variable_get(:@db)).to receive(:synchronize).and_raise(Sequel::PoolTimeout, 'timeout: 5.0')

      expect(@adapter.save_settings('go2', { 'a' => 1 }, 'DR')).to be(false)
      expect(messages).to eq([['error', '--- Database error while saving settings ---']])
    end

    it 'reports a database error (the upsert fails) as a database error' do
      # The adapter's own table has no (script, scope) key, so the upsert fails.
      @adapter = described_class.new(tmp_dir, :script_auto_settings)

      expect(@adapter.save_settings('go2', { 'a' => 1 }, 'DR')).to be(false)
      expect(messages).to eq([['error', '--- Database error while saving settings ---']])
    end

    it 'still reports any other error as unexpected and returns false' do
      @adapter = described_class.new(tmp_dir, :script_auto_settings)
      allow(@adapter.instance_variable_get(:@db)).to receive(:synchronize).and_raise(IOError, 'boom')

      expect(@adapter.save_settings('go2', { 'a' => 1 }, 'DR')).to be(false)
      expect(messages).to eq([['error', '--- Unexpected error while saving settings ---']])
    end
  end

  context 'with the production table' do
    before do
      SettingsSpecDB.prepare(tmp_dir)
      @adapter = described_class.new(tmp_dir, :script_auto_settings)
    end

    describe '#get_settings_by_scope_prefix' do
      it 'returns every row of the script whose scope starts with the prefix' do
        SettingsSpecDB.write(tmp_dir, 'core.banking', 'DR:Alpha', { 'a' => 1 })
        SettingsSpecDB.write(tmp_dir, 'core.banking', 'DR:Beta', { 'b' => 2 })
        SettingsSpecDB.write(tmp_dir, 'core.banking', 'DRF:Gamma', { 'c' => 3 })
        SettingsSpecDB.write(tmp_dir, 'core.banking', 'DR', { 'd' => 4 })
        SettingsSpecDB.write(tmp_dir, 'core', 'DR:Alpha', { 'e' => 5 })

        expect(@adapter.get_settings_by_scope_prefix('core.banking', 'DR:')).to eq(
          'DR:Alpha' => { 'a' => 1 }, 'DR:Beta' => { 'b' => 2 }
        )
      end

      it 'matches the prefix literally, not as a LIKE pattern' do
        SettingsSpecDB.write(tmp_dir, 's', 'D%:x', { 'a' => 1 })
        SettingsSpecDB.write(tmp_dir, 's', 'DR:x', { 'b' => 2 })
        SettingsSpecDB.write(tmp_dir, 's', 'D_:y', { 'c' => 3 })

        expect(@adapter.get_settings_by_scope_prefix('s', 'D%')).to eq('D%:x' => { 'a' => 1 })
        expect(@adapter.get_settings_by_scope_prefix('s', 'D_')).to eq('D_:y' => { 'c' => 3 })
      end

      it 'is case-sensitive' do
        SettingsSpecDB.write(tmp_dir, 's', 'dr:x', { 'a' => 1 })
        expect(@adapter.get_settings_by_scope_prefix('s', 'DR:')).to eq({})
      end

      it 'skips and logs a row it cannot load' do
        SettingsSpecDB.write_raw(tmp_dir, 's', 'DR:bad', 'garbage')
        SettingsSpecDB.write(tmp_dir, 's', 'DR:good', { 'a' => 1 })
        logged = []
        allow(Lich).to receive(:log) { |msg| logged << msg }

        expect(@adapter.get_settings_by_scope_prefix('s', 'DR:')).to eq('DR:good' => { 'a' => 1 })
        expect(logged.join).to include('scope=DR:bad')
      end

      it 'reads changes made through another connection' do
        expect(@adapter.get_settings_by_scope_prefix('s', '')).to eq({})
        SettingsSpecDB.write(tmp_dir, 's', 'x', { 'a' => 1 })
        expect(@adapter.get_settings_by_scope_prefix('s', '')).to eq('x' => { 'a' => 1 })
      end
    end

    describe '#update_settings!' do
      it 'yields {} for a missing row and writes what the block returns' do
        yielded = nil
        @adapter.update_settings!('s', 'x') { |h| yielded = h; h.merge('a' => 1) }
        expect(yielded).to eq({})
        expect(SettingsSpecDB.rows(tmp_dir)).to eq(%w[s x] => { 'a' => 1 })
      end

      it 'yields the stored row read fresh' do
        SettingsSpecDB.write(tmp_dir, 's', 'x', { 'a' => 1 })
        @adapter.update_settings!('s', 'x') { |h| h.merge('b' => 2) }
        expect(SettingsSpecDB.rows(tmp_dir)).to eq(%w[s x] => { 'a' => 1, 'b' => 2 })
      end

      it 'leaves the row alone and creates none when the block returns nil' do
        SettingsSpecDB.write(tmp_dir, 's', 'x', { 'a' => 1 })
        expect(@adapter.update_settings!('s', 'x') { |h| h['a'] = 2; nil }).to be_nil
        expect(@adapter.update_settings!('s', 'y') { nil }).to be_nil
        expect(SettingsSpecDB.rows(tmp_dir)).to eq(%w[s x] => { 'a' => 1 })
      end

      it 'raises and writes nothing when the block returns something else' do
        expect { @adapter.update_settings!('s', 'x') { [1] } }.to raise_error(TypeError, /Hash or nil, got Array/)
        expect(SettingsSpecDB.rows(tmp_dir)).to eq({})
      end

      it 'raises when the value cannot be serialized' do
        expect { @adapter.update_settings!('s', 'x') { { 'p' => proc {} } } }.to raise_error(TypeError)
        expect(SettingsSpecDB.rows(tmp_dir)).to eq({})
      end

      it "raises without yielding when the stored row can't be loaded" do
        SettingsSpecDB.write_raw(tmp_dir, 's', 'x', 'garbage')
        yielded = false
        expect { @adapter.update_settings!('s', 'x') { yielded = true; {} } }.to raise_error(TypeError)
        expect(yielded).to be(false)
        expect(SettingsSpecDB.rows(tmp_dir)).to eq(%w[s x] => :unreadable)
      end

      it "raises Sequel::DatabaseError, caused by ArgumentError, without yielding when the stored row is truncated" do
        SettingsSpecDB.write_raw(tmp_dir, 's', 'x', Marshal.dump({ 'a' => 'bbbbbb' })[0..-3])
        yielded = false
        expect { @adapter.update_settings!('s', 'x') { yielded = true; {} } }
          .to raise_error(Sequel::DatabaseError) { |e| expect(e.cause).to be_a(ArgumentError) }
        expect(yielded).to be(false)
        expect(SettingsSpecDB.rows(tmp_dir)).to eq(%w[s x] => :unreadable)
      end

      it 'raises, instead of reporting and returning nil, when the database refuses the write' do
        SettingsSpecDB.fail_writes_to(tmp_dir, 'x')
        expect { @adapter.update_settings!('s', 'x') { { 'a' => 1 } } }
          .to raise_error(Sequel::DatabaseError, /simulated write failure/)
        expect(SettingsSpecDB.rows(tmp_dir)).to eq({})
      end
    end

    describe '#save_settings!' do
      it 'writes the row without reading it, so it replaces a row that cannot be loaded' do
        SettingsSpecDB.write_raw(tmp_dir, 's', 'x', 'garbage')
        expect(@adapter.save_settings!('s', { 'a' => 1 }, 'x')).to eq('a' => 1)
        expect(SettingsSpecDB.rows(tmp_dir)).to eq(%w[s x] => { 'a' => 1 })
      end

      it 'raises and writes nothing for a non-Hash or unserializable value' do
        expect { @adapter.save_settings!('s', [1], 'x') }.to raise_error(TypeError, /must be a Hash, got Array/)
        expect { @adapter.save_settings!('s', { 'p' => proc {} }, 'x') }.to raise_error(TypeError)
        expect(SettingsSpecDB.rows(tmp_dir)).to eq({})
      end

      it 'raises when the database refuses the write' do
        SettingsSpecDB.fail_writes_to(tmp_dir, 'x')
        expect { @adapter.save_settings!('s', { 'a' => 1 }, 'x') }
          .to raise_error(Sequel::DatabaseError, /simulated write failure/)
        expect(SettingsSpecDB.rows(tmp_dir)).to eq({})
      end
    end

    describe '#scopes_by_prefix' do
      it "lists matching scopes literally, including rows that can't be loaded" do
        SettingsSpecDB.write(tmp_dir, 's', 'DR:a', { 'a' => 1 })
        SettingsSpecDB.write_raw(tmp_dir, 's', 'DR:bad', 'garbage')
        SettingsSpecDB.write(tmp_dir, 's', 'DRF:c', { 'c' => 1 })
        SettingsSpecDB.write(tmp_dir, 's', 'D%:d', { 'd' => 1 })
        SettingsSpecDB.write(tmp_dir, 'other', 'DR:e', { 'e' => 1 })

        expect(@adapter.scopes_by_prefix('s', 'DR:')).to contain_exactly('DR:a', 'DR:bad')
        expect(@adapter.scopes_by_prefix('s', 'D%')).to eq(['D%:d'])
        expect(@adapter.scopes_by_prefix('s', 'dr:')).to eq([])
      end
    end

    describe '#transaction' do
      it 'keeps nothing written inside it when the block raises' do
        expect {
          @adapter.transaction do
            @adapter.update_settings!('s', 'x') { { 'a' => 1 } }
            @adapter.update_settings!('s', 'y') { { 'b' => 2 } }
            raise 'boom'
          end
        }.to raise_error(RuntimeError, 'boom')
        expect(SettingsSpecDB.rows(tmp_dir)).to eq({})
      end

      it 'takes the write lock before the first read' do
        @adapter.transaction do
          other = Sequel.sqlite(SettingsSpecDB.path(tmp_dir), timeout: 0)
          begin
            expect { other.run('BEGIN IMMEDIATE') }.to raise_error(Sequel::DatabaseError, /locked|busy/i)
          ensure
            other.disconnect
          end
        end
      end

      it 'serializes read-modify-writes from separate processes' do
        workers = 4
        increments = 25
        script = <<~RUBY
          require #{File.expand_path('../../../support/lich_sqlite', __dir__).inspect}
          require #{File.expand_path('../../../../lib/common/settings/database_adapter', __dir__).inspect}
          module Lich; def self.log(*) = nil; end
          adapter = Lich::Common::DatabaseAdapter.new(ARGV[0], :script_auto_settings)
          #{increments}.times do
            adapter.update_settings!('s', 'counter') { |h| h.merge('n' => h.fetch('n', 0) + 1) }
          end
        RUBY
        pids = Array.new(workers) { Process.spawn(RbConfig.ruby, '-e', script, tmp_dir) }
        statuses = pids.map { |pid| Process.wait2(pid).last }

        expect(statuses).to all(be_success)
        expect(SettingsSpecDB.rows(tmp_dir)[%w[s counter]]).to eq('n' => workers * increments)
      end
    end
  end
end

RSpec.describe Lich::Common::DatabaseAdapter::HandoffLock do
  subject(:lock) { described_class.new }

  # Waits until thread is blocked (sleeping on the lock's queue or mutex).
  def wait_until_blocked(thread)
    Timeout.timeout(5) { Thread.pass until thread.status == 'sleep' || !thread.alive? }
  end

  it 'runs the block and returns its value' do
    expect(lock.synchronize { 42 }).to eq(42)
  end

  it 'lets one thread in at a time' do
    inside = 0
    most = 0
    counter = Mutex.new
    threads = Array.new(6) do
      Thread.new do
        20.times do
          lock.synchronize do
            counter.synchronize { most = [most, inside += 1].max }
            sleep 0.001
            counter.synchronize { inside -= 1 }
          end
        end
      end
    end
    threads.each(&:join)

    expect(most).to eq(1)
  end

  it 'hands itself to waiters in the order they arrived' do
    order = Queue.new
    release = Queue.new
    holder = Thread.new { lock.synchronize { release.pop } }
    wait_until_blocked(holder)
    waiters = Array.new(3) do |i|
      Thread.new { lock.synchronize { order << i } }.tap { |t| wait_until_blocked(t) }
    end
    release << true
    ([holder] + waiters).each(&:join)

    expect(Array.new(3) { order.pop }).to eq([0, 1, 2])
  end

  it 'gets a waiting thread in even while another thread takes it in a tight loop' do
    stop = false
    looper = Thread.new { lock.synchronize { sleep 0.001 } until stop }
    sleep 0.05
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    lock.synchronize { nil }
    waited = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    stop = true
    looper.join

    expect(waited).to be < 0.5
  end

  it 'holds back a kill to a waiting thread until it has had its turn, and is not stranded by it' do
    release = Queue.new
    holder = Thread.new { lock.synchronize { release.pop } }
    wait_until_blocked(holder)
    ran = false
    waiter = Thread.new { lock.synchronize { ran = true } }
    wait_until_blocked(waiter)
    waiter.kill
    expect(waiter.join(0.2)).to be_nil # the kill waits for the waiter's turn
    release << true
    holder.join
    waiter.join(5)

    expect(waiter).not_to be_alive
    expect(ran).to be(true)
    expect(Thread.new { lock.synchronize { :ok } }.join(5)&.value).to eq(:ok)
  end

  it "keeps a caller's own interrupt deferral while it waits" do
    release = Queue.new
    holder = Thread.new { lock.synchronize { release.pop } }
    wait_until_blocked(holder)
    after_wait = false
    caller_thread = Thread.new do
      Thread.handle_interrupt(Object => :never) do
        lock.synchronize { nil }
        after_wait = true # still inside the caller's deferral
      end
    end
    caller_thread.report_on_exception = false
    wait_until_blocked(caller_thread)
    caller_thread.raise(RuntimeError, 'script killed')
    release << true
    holder.join

    expect { caller_thread.join(5) }.to raise_error(RuntimeError, 'script killed')
    expect(after_wait).to be(true)
  end

  it 'hands itself on, in order, after a waiter killed in the queue has had its turn' do
    release = Queue.new
    order = Queue.new
    holder = Thread.new { lock.synchronize { release.pop } }
    wait_until_blocked(holder)
    first = Thread.new { lock.synchronize { order << :first } }
    wait_until_blocked(first)
    second = Thread.new { lock.synchronize { order << :second } }
    wait_until_blocked(second)
    first.kill # still queued behind holder
    release << true
    holder.join

    expect(second.join(5)).to eq(second)
    expect(first.join(5)).to eq(first)
    expect(first).not_to be_alive
    expect(Array.new(order.size) { order.pop }).to eq(%i[first second])
  end

  it 'defers an interrupt to its holder until it has released the lock' do
    in_block = Queue.new
    finished = false
    holder = Thread.new do
      lock.synchronize do
        in_block << true
        sleep 0.1
        finished = true
      end
    end
    holder.report_on_exception = false
    in_block.pop
    holder.raise(RuntimeError, 'script killed')

    expect { holder.join }.to raise_error(RuntimeError, 'script killed')
    expect(finished).to be(true)
    expect(Thread.new { lock.synchronize { :ok } }.join(5)&.value).to eq(:ok)
  end
end
