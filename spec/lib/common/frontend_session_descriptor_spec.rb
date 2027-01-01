# frozen_string_literal: true

require 'rspec'
require 'json'
require 'fileutils'
require 'rbconfig'
require 'socket'
require 'open3'
require 'timeout'
require 'tmpdir'

module Lich
  def self.log(msg)
    # silent in tests
  end unless respond_to?(:log)
end

require_relative '../../../lib/common/front-end'
require_relative '../../../lib/common/shutdown_watchdog'

# Session descriptor files (#2552): every descriptor names the process that
# wrote it, a Lich removes only the file it still owns, and descriptors left
# by a Lich that exited without cleanup are removed by the next Lich that
# writes one. Every example uses its own temporary session directory, never
# the real Dir.tmpdir/simutronics/sessions.
RSpec.describe Lich::Common::Frontend, 'session descriptors' do
  let(:frontend) { described_class }
  let(:root) { Dir.mktmpdir('lich-session-descriptors') }
  let(:dir) { File.join(root, 'simutronics', 'sessions') }
  let(:repo_root) { File.expand_path('../../..', __dir__) }
  # The host name as the descriptor holds it (see Frontend.session_hostname);
  # the 'host name' examples check the raw-byte cases explicitly.
  let(:hostname) { Socket.gethostname.dup.force_encoding(Encoding::UTF_8).scrub }
  # A pid that belonged to a process which has exited and been reaped.
  let(:dead_pid) do
    pid = Process.spawn(RbConfig.ruby, '-e', 'exit', out: File::NULL, err: File::NULL)
    Process.wait(pid)
    pid
  end

  # A descriptor as this Lich would write it for another process on this machine.
  # @return [Hash]
  def local(fields)
    { host: '127.0.0.1', hostname: hostname }.merge(fields)
  end

  # @param name [String] file name inside the session directory
  # @param content [String, Hash] raw text, or an object to write as JSON
  # @return [String] the path written
  def write_descriptor(name, content)
    FileUtils.mkdir_p(dir)
    path = File.join(dir, name)
    File.write(path, content.is_a?(String) ? content : JSON.generate(content))
    path
  end

  # @param path [String]
  # @return [Hash]
  def read_json(path)
    JSON.parse(File.read(path))
  end

  around do |example|
    saved = %i[@tmp_session_dir @session_file @session_hostname].to_h { |ivar| [ivar, frontend.instance_variable_get(ivar)] }
    frontend.instance_variable_set(:@tmp_session_dir, dir)
    frontend.instance_variable_set(:@session_file, nil)
    frontend.instance_variable_set(:@session_hostname, nil)
    example.run
  ensure
    saved.each { |ivar, value| frontend.instance_variable_set(ivar, value) }
    FileUtils.remove_entry(root) if File.exist?(root)
  end

  describe '.create_session_file' do
    it 'writes name, host and port as before, plus the pid of this process' do
      path = frontend.create_session_file('sparrow', '127.0.0.1', 41_234)

      expect(path).to eq(File.join(dir, 'Sparrow.session'))
      expect(frontend.session_file_location).to eq(path)
      expect(read_json(path)).to include('name' => 'sparrow', 'host' => '127.0.0.1', 'port' => 41_234, 'pid' => Process.pid)
      expect(read_json(path)).to include('hostname' => hostname)
      expect(read_json(path)['writer_token']).to match(/\A\h{32}\z/)
      expect(read_json(path).keys).to eq(%w[name host port pid hostname writer_token game_code])
    end

    it 'writes a null game_code when Account is not loaded' do
      hide_const('Lich::Common::Account')

      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)

      expect(read_json(path)).to include('game_code' => nil, 'port' => 1111)
    end

    it 'still writes the descriptor, with a null game_code, when the game code lookup raises' do
      stub_const('Lich::Common::Account', Module.new { def self.login_game_code = raise(NameError, 'XMLData') })

      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)

      expect(read_json(path)).to include('game_code' => nil, 'pid' => Process.pid)
    end

    it 'creates the session directory when it does not exist' do
      expect(File.exist?(dir)).to be(false)

      frontend.create_session_file('Sparrow', '127.0.0.1', 1111)

      expect(File.file?(File.join(dir, 'Sparrow.session'))).to be(true)
    end

    it 'writes nothing for a nil name' do
      expect(frontend.create_session_file(nil, '127.0.0.1', 1111)).to be_nil
      expect(File.exist?(dir)).to be(false)
      expect(frontend.session_file_location).to be_nil
    end

    it 'overwrites its own file when it writes the same name again (listener rebind)' do
      frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 2222)

      expect(read_json(path)['port']).to eq(2222)
      expect(Dir.children(dir)).to eq(['Sparrow.session'])
    end

    it 'removes its earlier file when it writes under a different name' do
      first = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      second = frontend.create_session_file('Robin', '127.0.0.1', 1111)

      expect(File.exist?(first)).to be(false)
      expect(frontend.session_file_location).to eq(second)
      expect(Dir.children(dir)).to eq(['Robin.session'])
    end

    it 'keeps its earlier name when another Lich has since rewritten that file' do
      first = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      File.write(first, JSON.generate(local(name: 'Sparrow', port: 2222, pid: Process.ppid)))

      frontend.create_session_file('Robin', '127.0.0.1', 1111)

      expect(read_json(first)['port']).to eq(2222)
    end
  end

  describe 'writing the file' do
    it 'leaves no temporary file behind' do
      frontend.create_session_file('Sparrow', '127.0.0.1', 1111)

      expect(Dir.children(dir)).to eq(['Sparrow.session'])
    end

    it 'writes in place when the rename is refused (Windows, while a reader holds the file open)' do
      frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      allow(File).to receive(:rename).and_raise(Errno::EACCES)

      path = frontend.create_session_file('Sparrow', '127.0.0.1', 2222)

      expect(read_json(path)).to include('port' => 2222, 'pid' => Process.pid)
      expect(Dir.children(dir)).to eq(['Sparrow.session'])
    end

    it 'never leaves a partial file when the writing thread is killed (name poller shutdown)' do
      leftovers = []
      300.times do |attempt|
        writer = Thread.new { frontend.create_session_file('Sparrow', '127.0.0.1', 1111) }
        sleep(rand * 0.0004)
        writer.kill
        writer.join(5) || raise('writer did not stop')
        frontend.cleanup_session_file
        remaining = Dir.exist?(dir) ? Dir.children(dir) : []
        leftovers << [attempt, remaining] unless remaining.empty?
        FileUtils.rm_rf(Dir.glob(File.join(dir, '{*,.*}')).reject { |entry| %w[. ..].include?(File.basename(entry)) })
      end

      expect(leftovers).to eq([])
    end
  end

  describe 'stale descriptor sweep (run by .create_session_file)' do
    it 'removes a file whose pid is no longer running' do
      stale = write_descriptor('Crow.session', local(name: 'Crow', port: 3333, pid: dead_pid))

      frontend.create_session_file('Sparrow', '127.0.0.1', 1111)

      expect(File.exist?(stale)).to be(false)
    end

    it 'keeps a file written on another machine or container, whose pid means nothing here' do
      elsewhere = write_descriptor('Crow.session', name: 'Crow', host: '127.0.0.1', port: 3333, pid: dead_pid,
                                                   hostname: "not-#{hostname}")

      frontend.create_session_file('Sparrow', '127.0.0.1', 1111)

      expect(File.exist?(elsewhere)).to be(true)
    end

    it 'prunes nothing when this machine has no host name to compare' do
      stale = write_descriptor('Crow.session', local(name: 'Crow', port: 3333, pid: dead_pid))
      allow(Socket).to receive(:gethostname).and_raise(SocketError)

      expect(frontend.prune_stale_session_files).to eq([])
      expect(File.exist?(stale)).to be(true)
    end

    it 'removes a stale file with the same name before writing its own' do
      write_descriptor('Sparrow.session', local(name: 'Sparrow', port: 3333, pid: dead_pid))

      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)

      expect(read_json(path)).to include('port' => 1111, 'pid' => Process.pid)
    end

    it 'returns the paths it removed and leaves every file it cannot prove stale' do
      stale = write_descriptor('Crow.session', local(name: 'Crow', port: 3333, pid: dead_pid))
      kept = {
        'live pid'               => write_descriptor('Live.session', local(name: 'Live', port: 1, pid: Process.ppid)),
        'pid 1 (EPERM or alive)' => write_descriptor('Init.session', local(name: 'Init', port: 1, pid: 1)),
        'older Lich, no pid'     => write_descriptor('Old.session', name: 'Old', host: '127.0.0.1', port: 1),
        'no hostname'            => write_descriptor('NoHost.session', name: 'NoHost', port: 1, pid: dead_pid),
        'pid as a string'        => write_descriptor('Str.session', local(name: 'Str', port: 1, pid: dead_pid.to_s)),
        'pid zero'               => write_descriptor('Zero.session', local(name: 'Zero', port: 1, pid: 0)),
        'negative pid'           => write_descriptor('Neg.session', local(name: 'Neg', port: 1, pid: -dead_pid)),
        'pid out of range'       => write_descriptor('Huge.session', local(name: 'Huge', port: 1, pid: 2**70)),
        'invalid JSON'           => write_descriptor('Bad.session', '{"name": "Bad", "pid": '),
        'empty file'             => write_descriptor('Empty.session', ''),
        'JSON array'             => write_descriptor('Array.session', JSON.generate([local(pid: dead_pid)])),
        'not a .session file'    => write_descriptor('Crow.json', local(name: 'Crow', pid: dead_pid)),
        'oversized file'         => write_descriptor('Big.session', JSON.generate(local(name: 'Big', pid: dead_pid, pad: 'x' * 70_000)))
      }

      FileUtils.mkdir_p(dir)
      expect(frontend.prune_stale_session_files).to eq([stale])
      kept.each { |why, path| expect(File.exist?(path)).to be(true), "removed the #{why} file" }
    end

    it 'leaves a symlink and its target alone, even when the target is stale' do
      target = File.join(root, 'elsewhere.session')
      File.write(target, JSON.generate(local(name: 'Crow', port: 3333, pid: dead_pid)))
      FileUtils.mkdir_p(dir)
      link = File.join(dir, 'Crow.session')
      begin
        File.symlink(target, link)
      rescue NotImplementedError, SystemCallError
        skip 'symlinks are not available here'
      end

      frontend.prune_stale_session_files

      expect(File.symlink?(link)).to be(true)
      expect(File.exist?(target)).to be(true)
    end

    it "leaves another user's file alone" do
      other = write_descriptor('Crow.session', local(name: 'Crow', port: 3333, pid: dead_pid))
      allow(File).to receive(:lstat).and_wrap_original do |original, path|
        stat = original.call(path)
        next stat unless path == other

        instance_double(File::Stat, file?: true, owned?: false)
      end

      frontend.prune_stale_session_files

      expect(File.exist?(other)).to be(true)
    end

    it 'skips an unreadable file without raising' do
      skip 'permission bits do not restrict this user' if Gem.win_platform? || Process.uid.zero?
      unreadable = write_descriptor('Crow.session', local(name: 'Crow', port: 3333, pid: dead_pid))
      File.chmod(0o000, unreadable)

      expect { frontend.create_session_file('Sparrow', '127.0.0.1', 1111) }.not_to raise_error
      expect(File.exist?(unreadable)).to be(true)
    ensure
      File.chmod(0o600, unreadable) if unreadable && File.exist?(unreadable)
    end

    it 'treats only "no such process" as gone, on either platform' do
      pid = 424_242
      path = write_descriptor('Crow.session', local(name: 'Crow', port: 3333, pid: pid))
      allow(Process).to receive(:kill).and_call_original

      allow(Process).to receive(:kill).with(0, pid).and_raise(Errno::EPERM)
      expect(frontend.prune_stale_session_files).to eq([])
      allow(Process).to receive(:kill).with(0, pid).and_raise(Errno::EINVAL)
      expect(frontend.prune_stale_session_files).to eq([])
      allow(Process).to receive(:kill).with(0, pid).and_return(1)
      expect(frontend.prune_stale_session_files).to eq([])
      expect(File.exist?(path)).to be(true)

      allow(Process).to receive(:kill).with(0, pid).and_raise(Errno::ESRCH)
      expect(frontend.prune_stale_session_files).to eq([path])
    end

    it 'returns no paths and does not raise when the directory does not exist' do
      expect(frontend.prune_stale_session_files).to eq([])
    end

    it 'removes the file of a Lich that was force-exited without cleanup (separate process)' do
      child = <<~RUBY
        module Lich; def self.log(*); end; end
        require #{File.expand_path('../../../lib/common/front-end', __dir__).inspect}
        Lich::Common::Frontend.instance_variable_set(:@tmp_session_dir, #{dir.inspect})
        Lich::Common::Frontend.create_session_file('Crow', '127.0.0.1', 3333)
        Process.exit!(1)
      RUBY
      _out, err, status = Timeout.timeout(60) { capture_child(child) }
      expect(status.exitstatus).to eq(1), err
      left_behind = File.join(dir, 'Crow.session')
      expect(File.exist?(left_behind)).to be(true)

      frontend.create_session_file('Sparrow', '127.0.0.1', 1111)

      expect(File.exist?(left_behind)).to be(false)
    end
  end

  describe '.cleanup_session_file' do
    it 'removes the file this process wrote' do
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)

      expect(frontend.cleanup_session_file).to be(true)
      expect(File.exist?(path)).to be(false)
    end

    it 'leaves the file when another Lich with the same name has rewritten it' do
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      File.write(path, JSON.generate(local(name: 'Sparrow', port: 2222, pid: Process.ppid)))

      expect(frontend.cleanup_session_file).to be(false)
      expect(read_json(path)['port']).to eq(2222)
    end

    it 'leaves the file when an older Lich (no pid) has rewritten it' do
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      File.write(path, JSON.generate(name: 'Sparrow', host: '127.0.0.1', port: 2222))

      expect(frontend.cleanup_session_file).to be(false)
      expect(File.exist?(path)).to be(true)
    end

    it 'leaves a file with this pid that another machine or container wrote' do
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      File.write(path, JSON.generate(name: 'Sparrow', host: '127.0.0.1', port: 2222, pid: Process.pid, hostname: "not-#{hostname}"))

      expect(frontend.cleanup_session_file).to be(false)
      expect(read_json(path)['port']).to eq(2222)
    end

    it 'leaves a file with this pid and host name that another process wrote (another writer_token)' do
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      File.write(path, JSON.generate(local(name: 'Sparrow', port: 2222, pid: Process.pid, writer_token: 'f' * 32)))

      expect(frontend.cleanup_session_file).to be(false)
      expect(read_json(path)['port']).to eq(2222)
    end

    it 'leaves a file it cannot parse' do
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      File.write(path, '')

      expect(frontend.cleanup_session_file).to be(false)
      expect(File.exist?(path)).to be(true)
    end

    it 'is a no-op before anything was written and after the file is gone' do
      expect(frontend.cleanup_session_file).to be(false)

      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      File.delete(path)

      expect { frontend.cleanup_session_file }.not_to raise_error
      expect(frontend.cleanup_session_file).to be(false)
    end
  end

  # Socket.gethostname returns a binary String, as it does on Linux and on
  # Windows Ruby; JSON refuses to encode one with a non-ASCII byte. The names
  # are "B<U+00DC>RO-PC" as raw bytes, and what the descriptor holds for them
  # (an invalid byte becomes U+FFFD), packed from hex to keep this file ASCII.
  describe 'host name' do
    {
      'UTF-8 bytes'        => %w[42c39c524f2d5043 42c39c524f2d5043],
      'Windows-1252 bytes' => %w[42dc524f2d5043 42efbfbd524f2d5043]
    }.each do |label, hex|
      raw, written = hex.map { |bytes| [bytes].pack('H*') }
      written = written.force_encoding(Encoding::UTF_8)

      context "with a non-ASCII name given as #{label}" do
        before { allow(Socket).to receive(:gethostname).and_return(raw) }

        it 'still writes the descriptor, and removes it on cleanup' do
          path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)

          expect(read_json(path)).to include('hostname' => written, 'pid' => Process.pid)
          expect(frontend.cleanup_session_file).to be(true)
          expect(File.exist?(path)).to be(false)
        end

        it 'recognises a stale descriptor written on this machine' do
          stale = write_descriptor('Crow.session', name: 'Crow', host: '127.0.0.1', port: 3333, pid: dead_pid,
                                                   hostname: written)

          expect(frontend.prune_stale_session_files).to eq([stale])
        end
      end
    end

    it 'still removes its own file when the host name changes after the write' do
      allow(Socket).to receive(:gethostname).and_return('old-name'.b, 'new-name'.b)
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)

      expect(frontend.cleanup_session_file).to be(true)
      expect(File.exist?(path)).to be(false)
    end

    it 'still removes its own file when the first host name lookup failed' do
      allow(Socket).to receive(:gethostname).and_invoke(->(*) { raise SocketError }, ->(*) { 'host'.b })
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      expect(read_json(path)['hostname']).to be_nil

      expect(frontend.cleanup_session_file).to be(true)
      expect(File.exist?(path)).to be(false)
    end

    it 'keeps a replacement another process wrote after its own failed lookup' do
      allow(Socket).to receive(:gethostname).and_raise(SocketError)
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      File.write(path, JSON.generate(name: 'Sparrow', host: '127.0.0.1', port: 2222, pid: Process.ppid, hostname: nil,
                                     writer_token: 'f' * 32))

      expect(frontend.cleanup_session_file).to be(false)
      expect(read_json(path)['port']).to eq(2222)
    end

    # The locale decides Ruby's default encodings; Lich sets neither. LANG=C
    # gives US-ASCII, and -E or RUBYOPT can also set an internal encoding,
    # which makes text-mode writes transcode (and raise on U+FFFD). That
    # includes the debug log: startup points $stderr at a text-mode file
    # (lib/init.rb), and Lich.log (lib/lich.rb) puts to it, so the child does
    # the same and keeps the default display_session: true.
    %w[-EUS-ASCII -EWindows-1252 -EWindows-1252:Windows-1252].each do |flag|
      it "writes, logs, removes and sweeps non-ASCII host names under #{flag} (separate process)" do
        stale = write_descriptor('Crow.session', name: 'Crow', host: '127.0.0.1', port: 3333, pid: dead_pid,
                                                 hostname: ['42efbfbd524f2d5043'].pack('H*').force_encoding(Encoding::UTF_8))
        log = File.join(root, 'debug.log')
        child = <<~RUBY
          $stderr = File.open(#{log.inspect}, 'w')
          module Lich; def self.log(msg); $stderr.puts "\#{Time.now.strftime('%Y-%m-%d %H:%M:%S')}: \#{msg}"; end; end
          require #{File.expand_path('../../../lib/common/front-end', __dir__).inspect}
          raw = ['42dc524f2d5043'].pack('H*')
          Socket.define_singleton_method(:gethostname) { raw.dup }
          Lich::Common::Frontend.instance_variable_set(:@tmp_session_dir, #{dir.inspect})
          path = Lich::Common::Frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
          written = !path.nil? && File.exist?(path)
          removed = Lich::Common::Frontend.cleanup_session_file
          puts JSON.generate(written: written, removed: removed, left: !path.nil? && File.exist?(path))
        RUBY
        out, err, status = Timeout.timeout(60) { capture_child(child, flag) }
        expect(status.success?).to be(true), "#{err}#{File.exist?(log) ? File.binread(log) : nil}"

        expect(JSON.parse(out.lines.last.to_s)).to eq('written' => true, 'removed' => true, 'left' => false)
        expect(File.exist?(stale)).to be(false)
        expect(File.binread(log)).to include('writing session descriptor to', 'Sparrow.session', '"hostname":"B\\ufffdRO-PC"')
      end
    end

    it 'asks again after a failed read' do
      allow(Socket).to receive(:gethostname).and_invoke(->(*) { raise SocketError }, ->(*) { 'host'.b })
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      expect(read_json(path)['hostname']).to be_nil

      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      expect(read_json(path)['hostname']).to eq('host')
    end
  end

  describe 'forced exit by the shutdown watchdog' do
    let(:watchdog) { Lich::Common::ShutdownWatchdog }

    # Fresh watchdog state, as shutdown_watchdog_spec does: an expired watchdog
    # stays armed, and arm refuses while it is.
    before do
      watchdog.instance_variable_set(:@armed, false)
      watchdog.instance_variable_set(:@thread, nil)
      watchdog.instance_variable_set(:@mutex, Mutex.new)
      watchdog.instance_variable_set(:@condition, ConditionVariable.new)
    end

    after { watchdog.disarm }

    it 'removes the descriptor before Process.exit!' do
      path = frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
      exits = Queue.new
      allow(Process).to receive(:exit!) { |code| exits << [code, File.exist?(path)] }

      watchdog.arm(timeout: 0.02)

      expect(Timeout.timeout(5) { exits.pop }).to eq([1, false])
    end

    it 'still exits when removing the descriptor hangs' do
      release = Queue.new
      allow(frontend).to receive(:cleanup_session_file) { release.pop }
      exits = Queue.new
      allow(Process).to receive(:exit!) { |code| exits << code }
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      watchdog.arm(timeout: 0.02)

      expect(Timeout.timeout(5) { exits.pop }).to eq(1)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      expect(elapsed).to be < (watchdog::SESSION_DESCRIPTOR_CLEANUP_SECONDS + 2)
    ensure
      release << true
    end

    it 'still exits when removing the descriptor raises' do
      allow(frontend).to receive(:cleanup_session_file).and_raise(Errno::EACCES)
      exits = Queue.new
      allow(Process).to receive(:exit!) { |code| exits << code }

      watchdog.arm(timeout: 0.02)

      expect(Timeout.timeout(5) { exits.pop }).to eq(1)
    end

    it 'leaves no descriptor behind when it force-exits a hung Lich (separate process)' do
      child = <<~RUBY
        module Lich; def self.log(*); end; end
        require #{File.expand_path('../../../lib/common/front-end', __dir__).inspect}
        require #{File.expand_path('../../../lib/common/shutdown_watchdog', __dir__).inspect}
        Lich::Common::Frontend.instance_variable_set(:@tmp_session_dir, #{dir.inspect})
        Lich::Common::Frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
        Lich::Common::ShutdownWatchdog.arm(timeout: 0.3)
        sleep 60 # a teardown step that never returns
      RUBY
      _out, err, status = Timeout.timeout(60) { capture_child(child) }

      expect(status.exitstatus).to eq(1), err
      expect(Dir.exist?(dir)).to be(true), 'the child never wrote its descriptor'
      expect(Dir.children(dir)).to eq([])
    end
  end

  # Runs +source+ in a fresh Ruby with this bundle loaded.
  # @param source [String]
  # @return [Array(String, String, Process::Status)]
  def capture_child(source, *ruby_flags)
    Open3.capture3(RbConfig.ruby, *ruby_flags, '-rbundler/setup', '-e', source, chdir: repo_root)
  end
end
