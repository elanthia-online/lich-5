# frozen_string_literal: true

require_relative '../spec_helper'
require 'open3'
require 'rbconfig'
require 'json'
require 'tmpdir'
require 'fileutils'

# Lich.max_debug_logs, Lich.max_debug_logs= and Lich.cleanup_debug_logs from
# the real lib/lich.rb, against a real SQLite file that a second connection
# locks (#1819). lib/lich.rb replaces the suite's Lich mock, so each example
# runs it in a child process; spec/lib/init_spec.rb covers the value rules
# (clamping, defaults, which files are deleted) against its own copy.
RSpec.describe 'persisted debug log retention' do
  let(:tmp_dir) { Dir.mktmpdir('lich-max-debug-logs') }

  after { FileUtils.remove_entry(tmp_dir) }

  # @param body [String] child Ruby that ends by printing one JSON document
  # @return [Object] the decoded result
  def real_retention(body, child_timeout: 30)
    source = <<~RUBY
      require 'sqlite3'
      require 'json'
      require './lib/lich'
      DIR = #{tmp_dir.inspect}
      PATH = File.join(DIR, 'lich.db3')
      # One real lock wait per attempt, kept short so the examples stay quick.
      Lich.define_singleton_method(:sqlite_busy_timeout_ms) { 100 }
      setup = SQLite3::Database.new(PATH)
      setup.execute('CREATE TABLE lich_settings (name TEXT NOT NULL, value TEXT, PRIMARY KEY(name))')
      setup.close
      db = Lich.open_sqlite_db(PATH)
      Lich.define_singleton_method(:db) { db }
      pauses = []
      Lich.define_singleton_method(:sleep) { |seconds| pauses << seconds }
      logged = []
      Lich.define_singleton_method(:log) { |message| logged << message }
      stored = lambda do
        reader = SQLite3::Database.new(PATH)
        begin
          reader.get_first_value("SELECT value FROM lich_settings WHERE name='max_debug_logs'")
        ensure
          reader.close
        end
      end
      # Class variables set in `def Lich.x` methods belong to the singleton class.
      cache = -> { Lich.singleton_class.class_variable_get(:@@max_debug_logs) }
      hold = lambda do |how|
        holder = SQLite3::Database.new(PATH)
        holder.execute("BEGIN \#{how}")
        holder
      end
      mono = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
      #{body}
    RUBY
    out = err = status = nil
    Open3.popen3(RbConfig.ruby, '-e', source, chdir: File.expand_path('../..', __dir__)) do |stdin, stdout, stderr, child|
      stdin.close
      readers = [stdout, stderr].map { |stream| Thread.new { stream.read } }
      timed_out = !child.join(child_timeout)
      if timed_out
        %w[TERM KILL].each do |signal|
          begin
            Process.kill(signal, child.pid)
          rescue Errno::ESRCH, Errno::EINVAL, ArgumentError
            # ESRCH: the child exited between the deadline check and the
            # signal. The others: Windows has no TERM; go on to KILL, or a
            # child stuck in a retry loop would outlive this example.
          end
          break if child.join(1)
        end
      end
      status = child.value
      out, err = readers.map(&:value)
      raise "retention child timed out after #{child_timeout}s; stdout: #{out}; stderr: #{err}" if timed_out
    end
    expect(status.success?).to be(true), "child #{status.inspect}: #{err}"
    JSON.parse(out)
  end

  describe 'Lich.max_debug_logs=' do
    it 'saves and caches the value when the database is free' do
      result = real_retention(<<~'RUBY')
        Lich.max_debug_logs = 35
        puts JSON.generate(cache: cache.call, stored: stored.call, read: Lich.max_debug_logs, pauses: pauses)
      RUBY
      expect(result).to eq('cache' => 35, 'stored' => '35', 'read' => 35, 'pauses' => [])
    end

    it 'gives up after two attempts while another connection keeps the write lock, and changes nothing' do
      result = real_retention(<<~'RUBY')
        Lich.max_debug_logs = 30
        holder = hold.call('IMMEDIATE')
        started = mono.call
        error = begin
          Lich.max_debug_logs = 50
          nil
        rescue SQLite3::BusyException => e
          e.class.name
        end
        waited = mono.call - started
        during = [cache.call, Lich.max_debug_logs]
        holder.execute('ROLLBACK')
        holder.close
        puts JSON.generate(error: error, waited: waited, pauses: pauses, during: during,
                           stored: stored.call, after: Lich.max_debug_logs)
      RUBY
      expect(result['error']).to eq('SQLite3::BusyException')
      expect(result['pauses']).to eq([0.1])
      expect(result['waited']).to be_between(0.15, 5)
      expect(result['during']).to eq([30, 30])
      expect(result['stored']).to eq('30')
      expect(result['after']).to eq(30)
    end

    it 'saves on the second attempt when the lock is released in between' do
      result = real_retention(<<~'RUBY')
        Lich.max_debug_logs = 30
        holder = hold.call('IMMEDIATE')
        Lich.define_singleton_method(:sleep) do |seconds|
          pauses << seconds
          holder.execute('ROLLBACK')
        end
        Lich.max_debug_logs = 50
        holder.close
        puts JSON.generate(pauses: pauses, cache: cache.call, stored: stored.call)
      RUBY
      expect(result).to eq('pauses' => [0.1], 'cache' => 50, 'stored' => '50')
    end

    it 'can be set again once the lock is gone after a failed attempt' do
      result = real_retention(<<~'RUBY')
        holder = hold.call('IMMEDIATE')
        failed = begin
          Lich.max_debug_logs = 50
          false
        rescue SQLite3::BusyException
          true
        end
        holder.execute('ROLLBACK')
        holder.close
        Lich.max_debug_logs = 60
        puts JSON.generate(failed: failed, cache: cache.call, stored: stored.call)
      RUBY
      expect(result).to eq('failed' => true, 'cache' => 60, 'stored' => '60')
    end

    it 'drops the cached value after a database error other than busy, so the next read loads what is stored' do
      result = real_retention(<<~'RUBY')
        Lich.max_debug_logs = 30
        real_execute = db.method(:execute)
        db.define_singleton_method(:execute) { |*| raise SQLite3::IOException, 'disk I/O error' }
        error = begin
          Lich.max_debug_logs = 50
          nil
        rescue SQLite3::Exception => e
          e.class.name
        end
        dropped = cache.call.nil?
        db.define_singleton_method(:execute) { |*args, &blk| real_execute.call(*args, &blk) }
        puts JSON.generate(error: error, dropped: dropped, pauses: pauses, read: Lich.max_debug_logs)
      RUBY
      expect(result).to eq('error' => 'SQLite3::IOException', 'dropped' => true, 'pauses' => [], 'read' => 30)
    end

    it 'drops the cached value when the writing thread is killed part way, so the next read loads what is stored' do
      result = real_retention(<<~'RUBY')
        Lich.max_debug_logs = 30
        real_execute = db.method(:execute)
        entered = Queue.new
        db.define_singleton_method(:execute) do |*args, &blk|
          real_execute.call(*args, &blk)
          entered << true
          sleep
        end
        writer = Thread.new { Lich.max_debug_logs = 50 }
        raise 'writer never reached the database' unless entered.pop(timeout: 5)
        writer.kill
        raise 'writer did not die' unless writer.join(5)
        dropped = cache.call.nil?
        db.define_singleton_method(:execute) { |*args, &blk| real_execute.call(*args, &blk) }
        puts JSON.generate(dropped: dropped, read: Lich.max_debug_logs, stored: stored.call)
      RUBY
      expect(result).to eq('dropped' => true, 'read' => 50, 'stored' => '50')
    end

    it 'leaves the cache at the written value when a first read overlaps the write' do
      result = real_retention(<<~'RUBY')
        Lich.max_debug_logs = 30
        Lich.singleton_class.class_variable_set(:@@max_debug_logs, nil)
        real_read = db.method(:get_first_value)
        reading = Queue.new
        release = Queue.new
        db.define_singleton_method(:get_first_value) do |*args|
          value = real_read.call(*args)
          reading << true
          release.pop
          value
        end
        reader = Thread.new { Lich.max_debug_logs }
        raise 'reader never reached the database' unless reading.pop(timeout: 5)
        writer = Thread.new { Lich.max_debug_logs = 50 }
        sleep 0.2
        writer_waited = writer.alive?
        release << true
        raise 'threads did not finish' unless reader.join(5) && writer.join(5)
        puts JSON.generate(writer_waited: writer_waited, reader_saw: reader.value, cache: cache.call, stored: stored.call)
      RUBY
      expect(result).to eq('writer_waited' => true, 'reader_saw' => 30, 'cache' => 50, 'stored' => '50')
    end
  end

  describe 'Lich.max_debug_logs' do
    it 'gives up after two attempts while another connection keeps the file locked, and caches nothing' do
      result = real_retention(<<~'RUBY')
        seed = SQLite3::Database.new(PATH)
        seed.execute("INSERT INTO lich_settings(name,value) VALUES('max_debug_logs','42')")
        seed.close
        holder = hold.call('EXCLUSIVE')
        started = mono.call
        error = begin
          Lich.max_debug_logs
          nil
        rescue SQLite3::BusyException => e
          e.class.name
        end
        waited = mono.call - started
        unresolved = cache.call.nil?
        holder.execute('ROLLBACK')
        holder.close
        puts JSON.generate(error: error, waited: waited, pauses: pauses, unresolved: unresolved, after: Lich.max_debug_logs)
      RUBY
      expect(result['error']).to eq('SQLite3::BusyException')
      expect(result['pauses']).to eq([0.1])
      expect(result['waited']).to be_between(0.15, 5)
      expect(result['unresolved']).to be true
      expect(result['after']).to eq(42)
    end

    it 'reads on the second attempt when the lock is released in between' do
      result = real_retention(<<~'RUBY')
        seed = SQLite3::Database.new(PATH)
        seed.execute("INSERT INTO lich_settings(name,value) VALUES('max_debug_logs','42')")
        seed.close
        holder = hold.call('EXCLUSIVE')
        Lich.define_singleton_method(:sleep) do |seconds|
          pauses << seconds
          holder.execute('ROLLBACK')
        end
        value = Lich.max_debug_logs
        holder.close
        puts JSON.generate(value: value, pauses: pauses, cache: cache.call)
      RUBY
      expect(result).to eq('value' => 42, 'pauses' => [0.1], 'cache' => 42)
    end

    it 'keeps the default and the minimum when the database is free' do
      result = real_retention(<<~'RUBY')
        default = Lich.max_debug_logs
        Lich.max_debug_logs = 0
        puts JSON.generate(default: default, floor: Lich.max_debug_logs, stored: stored.call)
      RUBY
      expect(result).to eq('default' => 20, 'floor' => 1, 'stored' => '1')
    end

    it 'does not touch the database again once the value is cached' do
      result = real_retention(<<~'RUBY')
        Lich.max_debug_logs = 30
        holder = hold.call('EXCLUSIVE')
        value = Lich.max_debug_logs
        holder.execute('ROLLBACK')
        holder.close
        puts JSON.generate(value: value, pauses: pauses)
      RUBY
      expect(result).to eq('value' => 30, 'pauses' => [])
    end
  end

  describe 'Lich.cleanup_debug_logs' do
    let(:logs) do
      <<~'RUBY'
        log_dir = File.join(DIR, 'logs')
        Dir.mkdir(log_dir)
        25.times { |n| File.write(File.join(log_dir, format('debug-2025-01-01-00-%02d-00-000.log', n)), '') }
        left = -> { Dir.children(log_dir).sort }
      RUBY
    end

    it 'deletes nothing and logs it when the retention limit cannot be read' do
      result = real_retention(<<~RUBY)
        #{logs}
        seed = SQLite3::Database.new(PATH)
        seed.execute("INSERT INTO lich_settings(name,value) VALUES('max_debug_logs','3')")
        seed.close
        holder = hold.call('EXCLUSIVE')
        Lich.cleanup_debug_logs(log_dir)
        kept_while_locked = left.call.length
        holder.execute('ROLLBACK')
        holder.close
        Lich.cleanup_debug_logs(log_dir)
        puts JSON.generate(kept_while_locked: kept_while_locked, logged: logged, pauses: pauses, kept_after: left.call)
      RUBY
      expect(result['kept_while_locked']).to eq(25)
      expect(result['pauses']).to eq([0.1])
      # sqlite3 2.x appends the statement to the message; only the start is pinned.
      expect(result['logged'].length).to eq(1)
      expect(result['logged'].first).to start_with('error: debug log cleanup skipped, could not read the retention limit: database is locked')
      expect(result['kept_after']).to eq(%w[debug-2025-01-01-00-22-00-000.log debug-2025-01-01-00-23-00-000.log
                                            debug-2025-01-01-00-24-00-000.log])
    end

    it 'keeps the newest files up to the saved limit when the database is free' do
      result = real_retention(<<~RUBY)
        #{logs}
        Lich.max_debug_logs = 24
        Lich.cleanup_debug_logs(log_dir)
        puts JSON.generate(count: left.call.length, oldest: left.call.first, logged: logged)
      RUBY
      expect(result).to eq('count' => 24, 'oldest' => 'debug-2025-01-01-00-01-00-000.log', 'logged' => [])
    end
  end
end
