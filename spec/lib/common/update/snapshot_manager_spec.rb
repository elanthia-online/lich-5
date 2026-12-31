# frozen_string_literal: true

require_relative 'update_spec_helper'

# Every example runs on a real, throwaway filesystem: LIB_DIR comes from
# update_spec_helper, and LICH_DIR, SCRIPT_DIR and BACKUP_DIR are replaced
# here so nothing leaks between examples or into other update specs.
RSpec.describe Lich::Util::Update::SnapshotManager do
  let(:manager) { described_class.new }
  let(:lich_name) { File.basename($PROGRAM_NAME) }
  let(:root) { Dir.mktmpdir('snapshot-manager-spec') }
  let(:lich_dir) { File.join(root, 'lich') }
  let(:script_dir) { File.join(lich_dir, 'scripts') }
  let(:backup_dir) { File.join(lich_dir, 'backup') }

  before do
    FileUtils.mkdir_p([script_dir, backup_dir])
    stub_const('LICH_DIR', lich_dir)
    stub_const('SCRIPT_DIR', script_dir)
    stub_const('BACKUP_DIR', backup_dir)
    # Other spec files define a top-level respond with a different
    # signature (one requires an argument), and which one is loaded
    # depends on how the suite is split, so never rely on the global one.
    allow(manager).to receive(:respond)
    # Rename retries on Windows wait between attempts; never really sleep.
    allow(manager).to receive(:sleep)
  end

  after do
    # Restore permissions changed by the unreadable-file examples so the
    # tree can be removed. Symlinks are skipped: chmod follows them, and a
    # dangling one would raise.
    unlock_tree(root) if File.exist?(root)
    FileUtils.remove_entry(root, true)
  end

  # Gives the owner full access to +path+ and, for a directory, everything
  # under it, fixing each directory before listing it.
  def unlock_tree(path)
    return if File.symlink?(path)

    File.chmod(0o700, path)
    Dir.children(path).each { |name| unlock_tree(File.join(path, name)) } if File.directory?(path)
  end

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end

  # Lays down a live install of +version+: lich.rbw, lib/ and scripts/.
  def install(version, extra_lib: {})
    write(File.join(LICH_DIR, lich_name), "# lich #{version}\n")
    write(File.join(LIB_DIR, 'version.rb'), "LICH_VERSION = '#{version}'\n")
    write(File.join(LIB_DIR, 'common', 'util.rb'), "# util #{version}\n")
    extra_lib.each { |rel, content| write(File.join(LIB_DIR, rel), content) }
    write(File.join(SCRIPT_DIR, 'go2.lic'), "# go2 #{version}\n")
    write(File.join(SCRIPT_DIR, 'map.lic'), "# map #{version}\n")
    write(File.join(SCRIPT_DIR, 'mine.lic'), "# user script\n")
  end

  # Writes a snapshot directory by hand. +omit+ drops parts to model the
  # incomplete directories older Lich versions left behind. With +staged+
  # it carries the marker #snapshot writes, as one this version published.
  def make_snapshot(stamp, version, omit: [], staged: false)
    dir = File.join(BACKUP_DIR, "L5-snapshot-#{stamp}")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, described_class::STAGED_MARKER_NAME), '') if staged
    write(File.join(dir, lich_name), "# lich #{version}\n") unless omit.include?(:lich)
    write(File.join(dir, 'lib', 'version.rb'), "LICH_VERSION = '#{version}'\n") unless omit.include?(:version)
    write(File.join(dir, 'lib', 'common', 'util.rb'), "# util #{version}\n") unless omit.include?(:lib)
    unless omit.include?(:scripts)
      write(File.join(dir, 'scripts', 'go2.lic'), "# go2 #{version}\n")
      write(File.join(dir, 'scripts', 'map.lic'), "# map #{version}\n")
    end
    dir
  end

  def published
    Dir.glob(File.join(BACKUP_DIR, 'L5-snapshot-*'))
  end

  def staging
    Dir.glob(File.join(BACKUP_DIR, 'L5-staging-*'))
  end

  def revert_temp_dirs
    [LIB_DIR, SCRIPT_DIR, LICH_DIR].flat_map { |dir| Dir.glob(File.join(dir, '.lich5-revert-*')) }
  end

  # Relative path => content for every file under +dir+.
  def tree(dir)
    Dir.glob('**/*', File::FNM_DOTMATCH, base: dir).each_with_object({}) do |rel, acc|
      path = File.join(dir, rel)
      acc[rel] = File.binread(path) if File.file?(path)
    end
  end

  def live_state
    { lib: tree(LIB_DIR), scripts: tree(SCRIPT_DIR), lich: File.read(File.join(LICH_DIR, lich_name)) }
  end

  def skip_unless_permissions_enforced
    skip 'file permissions are not enforced for root' if Process.respond_to?(:uid) && Process.uid.zero?
    skip 'chmod 000 does not block reads on Windows' if Gem.win_platform?
  end

  def symlinks_supported?
    probe = File.join(root, 'symlink-probe')
    File.symlink(root, probe)
    File.delete(probe)
    true
  rescue NotImplementedError, SystemCallError
    false
  end

  def capture_responses
    messages = []
    allow(manager).to receive(:respond) { |msg = ''| messages << msg.to_s }
    messages
  end

  describe '.declared_version' do
    def version_of(content)
      path = File.join(root, 'version.rb')
      File.write(path, content)
      described_class.declared_version(path)
    end

    it 'reads the assignment, not a comment above it that mentions one' do
      expect(version_of("# Example: LICH_VERSION = '6.0.0'\nLICH_VERSION = 'v6'\n")).to eq('v6')
    end

    it 'reads an assignment on line 1 behind a UTF-8 byte-order mark, as Ruby runs it' do
      expect(version_of("#{described_class::UTF8_BOM}LICH_VERSION = '5.25.0'\n".b)).to eq('5.25.0')
    end

    it 'reverts a snapshot whose lib/version.rb starts with a byte-order mark' do
      install('5.22.0')
      dir = make_snapshot('2026-10-01-00-00-00', '5.21.0')
      File.binwrite(File.join(dir, 'lib', 'version.rb'), "#{described_class::UTF8_BOM}LICH_VERSION = '5.21.0'\n".b)
      allow(Lich::Util::Update).to receive(:clear_branch_tracking)

      manager.revert

      expect(File.binread(File.join(LIB_DIR, 'version.rb'))).to start_with(described_class::UTF8_BOM)
    end

    # Forms some forks' version files use, which main's reader accepted.
    {
      'an assignment split across lines'            => "LICH_VERSION =\n  '5.21.0'\n",
      'a qualified constant'                        => "::LICH_VERSION = '5.21.0'\n",
      'a split assignment behind a byte-order mark' => "#{described_class::UTF8_BOM}LICH_VERSION =\n  '5.21.0'\n".b
    }.each do |form, content|
      it "reverts a snapshot main wrote with #{form}" do
        install('5.22.0')
        dir = make_snapshot('2026-10-01-00-00-00', '5.21.0')
        File.binwrite(File.join(dir, 'lib', 'version.rb'), content)
        allow(Lich::Util::Update).to receive(:clear_branch_tracking)
        messages = capture_responses

        manager.revert

        expect(File.binread(File.join(LIB_DIR, 'version.rb'))).to eq(content)
        expect(messages).to include('Lich5 has been reverted to Lich5 version 5.21.0')
      end
    end

    it 'prefers an assignment at the start of a line to an earlier comment that mentions one' do
      expect(version_of("# was LICH_VERSION = '1.0.0'\nLICH_VERSION = '5.25.0'\n")).to eq('5.25.0')
    end

    it 'reads an indented assignment, as in a module body' do
      expect(version_of("module Lich\n  LICH_VERSION = '5.25.0'\nend\n")).to eq('5.25.0')
    end
  end

  describe '#new_data_backup_dir' do
    it 'uses a prefix that #revert\'s snapshot glob cannot match' do
      data_backup_dir = manager.new_data_backup_dir

      expect(File.basename(data_backup_dir)).to start_with('L5-databackup-')
      expect(published).to be_empty
    end

    it 'never returns the same directory for two calls in the same second' do
      # Regression guard: a bare mkdir_p on a second-resolution timestamp
      # would let two calls within the same wall-clock second (e.g. two
      # multiboxed Lich processes autostarting after an update) collide on
      # the same directory and silently clobber each other's backup.
      expect(manager.new_data_backup_dir).not_to eq(manager.new_data_backup_dir)
    end
  end

  # Runs +action+ in its own thread. The first call of +mod+.+meth+ in
  # that thread for which the block is true parks the thread just before
  # the call (just after it returns, with +after: true+); it is then killed
  # and let go. With +then_raise_when+, the first later call of the same
  # method that it matches parks the thread again and it gets an async
  # Thread#raise, like the second terminate Ruby sends threads still
  # running at exit.
  def kill_during(action, mod, meth, then_raise_when: nil, after: false, &park_if)
    events = Queue.new
    resume = Queue.new
    pending = [park_if, then_raise_when].compact
    park = lambda do |args|
      return unless Thread.current[:kill_under_test] && pending.first&.call(*args)

      pending.shift
      events << :parked
      resume.pop
    end
    allow(mod).to receive(meth).and_wrap_original do |original, *args, **kwargs, &block|
      park.call(args) unless after
      result = original.call(*args, **kwargs, &block)
      park.call(args) if after
      result
    end
    victim = Thread.new do
      Thread.current[:kill_under_test] = true
      action.call
    end
    victim.report_on_exception = false
    expect(events.pop(timeout: 30)).to eq(:parked)
    victim.kill
    resume << true
    if then_raise_when
      expect(events.pop(timeout: 10)).to eq(:parked), 'the undo never reached the second interruption'
      victim.raise(RuntimeError, 'interrupted again')
      resume << true
    end
    begin
      expect(victim.join(30)).to eq(victim)
    rescue RuntimeError => e
      raise unless e.message == 'interrupted again'
    end
  end

  # Runs +action+ in its own thread and parks it just after the +nth+ call
  # of +owner+'s method +meth+ (a private SnapshotManager method). Yields
  # while it is parked, then lets it finish and returns its value (or the
  # error it raised).
  def while_parked_after(action, owner, meth, nth: 1)
    parked = Queue.new
    resume = Queue.new
    real = owner.method(meth)
    calls = 0
    owner.define_singleton_method(meth) do |*args, **kwargs, &block|
      result = real.call(*args, **kwargs, &block)
      calls += 1
      if calls == nth
        parked << true
        resume.pop
      end
      result
    end
    worker = Thread.new do
      action.call
    rescue StandardError => e
      e
    end
    begin
      expect(parked.pop(timeout: 30)).to be(true)
      yield
    ensure
      resume << true
    end
    expect(worker.join(30)).to eq(worker)
    worker.value
  end

  def revert_lock_path
    File.join(BACKUP_DIR, described_class::REVERT_LOCK_NAME)
  end

  # Takes the revert lock with +mode+ through a separate open file, as
  # another process would. flock locks belong to the open file, so this
  # conflicts with the manager's own open even within one process.
  def hold_revert_lock(mode)
    File.open(revert_lock_path, File::RDWR | File::CREAT, 0o644) do |lock|
      expect(lock.flock(mode | File::LOCK_NB)).to be_truthy
      yield
    end
  end

  def revert_lock_free?
    File.open(revert_lock_path, File::RDWR | File::CREAT, 0o644) { |lock| lock.flock(File::LOCK_EX | File::LOCK_NB) ? true : false }
  end

  describe '#snapshot' do
    before { install('5.22.0') }

    it 'publishes a complete snapshot and leaves no staging directory' do
      dir = manager.snapshot

      expect(published).to eq([dir])
      expect(staging).to be_empty
      expect(File.read(File.join(dir, lich_name))).to eq("# lich 5.22.0\n")
      expect(File.read(File.join(dir, 'scripts', 'go2.lic'))).to eq("# go2 5.22.0\n")
      expect(File.exist?(File.join(dir, 'scripts', 'mine.lic'))).to be(false)
    end

    it 'puts LIB_DIR\'s contents in lib/ even when LIB_DIR is not named lib (--lib-dir)' do
      expect(File.basename(LIB_DIR)).not_to eq('lib')

      dir = manager.snapshot

      expect(tree(File.join(dir, 'lib'))).to eq(tree(LIB_DIR))
      expect(Dir.children(dir).sort).to eq([lich_name, 'lib', 'scripts', described_class::STAGED_MARKER_NAME].sort)
    end

    it 'keeps every top-level file an update overwrites except Gemfile.lock' do
      expect(described_class::SNAPSHOT_TOP_LEVEL_FILES).to eq(Lich::Util::Update::ReleaseInstaller::TOP_LEVEL_FILES - %w[Gemfile.lock])
    end

    it 'copies Gemfile and LICENSE but never Gemfile.lock, which no Lich archive ships' do
      write(File.join(LICH_DIR, 'Gemfile'), "# Gemfile 5.22.0\n")
      write(File.join(LICH_DIR, 'Gemfile.lock'), "# lock 5.22.0\n")
      write(File.join(LICH_DIR, 'LICENSE'), "# LICENSE\n")

      dir = manager.snapshot

      expect(File.read(File.join(dir, 'Gemfile'))).to eq("# Gemfile 5.22.0\n")
      expect(File.read(File.join(dir, 'LICENSE'))).to eq("# LICENSE\n")
      expect(File.exist?(File.join(dir, 'Gemfile.lock'))).to be(false)
    end

    it 'skips a top-level directory, dangling link or unreadable file instead of failing' do
      skip_unless_permissions_enforced
      skip 'symlinks are not available on this platform' unless symlinks_supported?
      write(File.join(LICH_DIR, 'LICENSE', 'notice.txt'), "# notice\n")
      File.symlink(File.join(root, 'missing'), File.join(LICH_DIR, 'Gemfile.lock'))
      write(File.join(LICH_DIR, 'Gemfile'), "# Gemfile\n")
      File.chmod(0o000, File.join(LICH_DIR, 'Gemfile'))

      dir = manager.snapshot

      expect(%w[Gemfile Gemfile.lock LICENSE].select { |file| File.exist?(File.join(dir, file)) }).to be_empty
    end

    it 'copies the bytes of a linked top-level file' do
      skip 'symlinks are not available on this platform' unless symlinks_supported?
      write(File.join(root, 'checkout', 'Gemfile'), "# linked Gemfile\n")
      File.symlink(File.join(root, 'checkout', 'Gemfile'), File.join(LICH_DIR, 'Gemfile'))

      dir = manager.snapshot

      expect(File.symlink?(File.join(dir, 'Gemfile'))).to be(false)
      expect(File.read(File.join(dir, 'Gemfile'))).to eq("# linked Gemfile\n")
    end

    it 'is not restored by #revert, which leaves the live top-level files as they are' do
      write(File.join(LICH_DIR, 'Gemfile'), "# Gemfile 5.22.0\n")
      manager.snapshot
      write(File.join(LICH_DIR, 'Gemfile'), "# Gemfile other\n")
      write(File.join(LICH_DIR, 'Gemfile.lock'), "# lock other\n")

      manager.revert

      expect(File.read(File.join(LICH_DIR, 'Gemfile'))).to eq("# Gemfile other\n")
      expect(File.read(File.join(LICH_DIR, 'Gemfile.lock'))).to eq("# lock other\n")
    end

    it 'marks the snapshot as staged, so #revert never treats it as an older Lich\'s' do
      FileUtils.rm_f(File.join(SCRIPT_DIR, 'map.lic'))
      dir = manager.snapshot
      write(File.join(SCRIPT_DIR, 'map.lic'), "# map installed later\n")
      messages = capture_responses

      manager.revert

      expect(File.file?(File.join(dir, described_class::STAGED_MARKER_NAME))).to be(true)
      expect(messages.join("\n")).to include('reverted to Lich5 version 5.22.0')
      expect(messages).to include('    map.lic')
    end

    context 'when a revert on the same installation is running' do
      let(:refusal) { 'Another update, snapshot or revert is running on this installation, so no snapshot was saved and nothing was changed.' }

      it 'raises, says so and copies nothing while the lock is held exclusively' do
        messages = capture_responses
        error = nil

        hold_revert_lock(File::LOCK_EX) do
          manager.snapshot
        rescue StandardError => e
          error = e
        end

        expect(published).to be_empty
        expect(staging).to be_empty
        expect(messages).to include(refusal)
        expect(error).to be_a(described_class::RevertRunningError)
        expect(messages.join("\n")).not_to include('backed up to')
      end

      # A snapshot copying lib/ while a revert in another session has it
      # half swapped would publish a mix of the two versions that can pass
      # #revert's completeness check.
      it 'publishes nothing at any point of a revert\'s swap' do
        total = nil
        nth = 0
        while total.nil? || nth < total
          nth += 1
          FileUtils.rm_rf(Dir.glob(File.join(BACKUP_DIR, 'L5-*')))
          install('5.22.0')
          older = make_snapshot('2026-10-01-00-00-00', '5.21.0')
          reverting = described_class.new
          allow(reverting).to receive(:respond)
          second = described_class.new
          allow(second).to receive(:respond)
          renames = 0
          real_move = reverting.method(:move_entry)
          reverting.define_singleton_method(:move_entry) do |*args|
            renames += 1
            real_move.call(*args)
          end
          outcome = nil

          while_parked_after(-> { reverting.revert }, reverting, :move_entry, nth: nth) do
            outcome = begin
              second.snapshot
            rescue StandardError => e
              e
            end
          end

          expect(published).to eq([older]), "after swap rename #{nth}: #{outcome.inspect}"
          expect(staging).to be_empty
          expect(outcome).to be_a(described_class::RevertRunningError)
          expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
          total ||= renames
        end
        expect(total).to be >= 10
      end

      it 'refuses, and copies nothing, while another snapshot holds the lock' do
        messages = capture_responses
        error = nil

        hold_revert_lock(File::LOCK_EX) do
          manager.snapshot
        rescue StandardError => e
          error = e
        end

        expect(published).to be_empty
        expect(staging).to be_empty
        expect(error).to be_a(described_class::RevertRunningError)
        expect(messages).to include(refusal)
      end

      # Two updates in different sessions of one installation installing at
      # the same time could leave a mix of both releases, so the second one is
      # refused while the first is still inside its snapshot block.
      it 'refuses a second update while the first is downloading and installing' do
        second = described_class.new
        second_messages = []
        allow(second).to receive(:respond) { |msg = ''| second_messages << msg.to_s }
        outcome = nil
        blocked = false

        first_dir = manager.snapshot do |dir|
          outcome = begin
            second.snapshot { blocked = true }
          rescue StandardError => e
            e
          end
          dir
        end

        expect(outcome).to be_a(described_class::RevertRunningError)
        expect(blocked).to be(false)
        expect(second_messages).to include(refusal)
        expect(second_messages).to include('Run the command again once it has finished.')
        expect(published).to eq([first_dir])
        expect(staging).to be_empty
        expect(revert_lock_free?).to be(true)
      end

      it 'stops a revert started while it is copying, and still publishes' do
        reverting = described_class.new
        messages = []
        allow(reverting).to receive(:respond) { |msg = ''| messages << msg.to_s }
        older = make_snapshot('2026-10-01-00-00-00', '5.21.0')
        before = live_state

        dir = while_parked_after(-> { manager.snapshot }, manager, :copy_core_files) do
          reverting.revert
        end

        expect(messages).to include('Another revert, a snapshot or an update is running on this installation. Nothing was changed.')
        expect(live_state).to eq(before)
        expect(revert_temp_dirs).to be_empty
        expect(published.sort).to eq([older, dir].sort)
      end

      it 'releases the lock when it publishes and when a copy fails' do
        manager.snapshot
        expect(revert_lock_free?).to be(true)

        allow(FileUtils).to receive(:cp_r).and_raise(Errno::EIO)
        expect { manager.snapshot }.to raise_error(Errno::EIO)
        expect(revert_lock_free?).to be(true)
      end

      it 'still takes the snapshot when the filesystem does not support flock' do
        allow(File).to receive(:open).and_wrap_original do |original, *args, **kwargs, &block|
          file = original.call(*args, **kwargs)
          allow(file).to receive(:flock).and_raise(Errno::ENOLCK) if args.first == revert_lock_path
          next file unless block

          begin
            block.call(file)
          ensure
            file.close
          end
        end
        messages = capture_responses

        dir = manager.snapshot

        expect(published).to eq([dir])
        expect(messages.grep(/continuing without the lock/)).not_to be_empty
      end
    end

    it 'produces a snapshot that #revert accepts and restores' do
      dir = manager.snapshot
      before_update = live_state
      install('5.23.0', extra_lib: { 'new_in_5_23.rb' => "# new\n" })

      messages = capture_responses
      manager.revert

      expect(live_state).to eq(before_update)
      expect(messages.join("\n")).to include(dir).and include('reverted to Lich5 version 5.22.0')
    end

    it 'creates BACKUP_DIR when it does not exist yet' do
      FileUtils.remove_entry(BACKUP_DIR)

      dir = manager.snapshot

      expect(File.directory?(dir)).to be(true)
    end

    it 'never shows an L5-snapshot-* directory while the copy is still running' do
      seen_during_copy = nil
      allow(FileUtils).to receive(:cp_r).and_wrap_original do |original, *args, **kwargs|
        seen_during_copy = published
        original.call(*args, **kwargs)
      end

      manager.snapshot

      expect(seen_during_copy).to eq([])
    end

    it 'removes the staging directory and publishes nothing when a lib file cannot be read' do
      skip_unless_permissions_enforced
      write(File.join(LIB_DIR, 'zz_locked.rb'), "# locked\n")
      File.chmod(0o000, File.join(LIB_DIR, 'zz_locked.rb'))
      messages = capture_responses

      expect { manager.snapshot }.to raise_error(Errno::EACCES)

      expect(published).to be_empty
      expect(staging).to be_empty
      expect(messages.join("\n")).to include('No snapshot was saved')
    end

    it 'publishes nothing when the launcher is not in LICH_DIR (--home pointing elsewhere)' do
      File.delete(File.join(LICH_DIR, lich_name))

      expect { manager.snapshot }.to raise_error(Errno::ENOENT)

      expect(published).to be_empty
      expect(staging).to be_empty
    end

    it 'gives a second snapshot in the same second its own, later-sorting name' do
      allow(Time).to receive(:now).and_return(Time.new(2026, 10, 18, 12, 0, 0))

      first = manager.snapshot
      install('5.22.1')
      second = manager.snapshot

      expect(first).to end_with('L5-snapshot-2026-10-18-12-00-00')
      expect(second).to end_with('L5-snapshot-2026-10-18-12-00-00-01')
      expect(File.read(File.join(first, lich_name))).to eq("# lich 5.22.0\n")
      expect(published.max).to eq(second)
    end

    it 'treats EACCES as a collision when another snapshot took the name first (Windows)' do
      allow(Time).to receive(:now).and_return(Time.new(2026, 10, 18, 12, 0, 0))
      base = File.join(BACKUP_DIR, 'L5-snapshot-2026-10-18-12-00-00')
      allow(File).to receive(:rename).and_wrap_original do |original, from, to|
        if to == base
          # Another instance publishes between the existence check and the
          # rename; Windows then reports EACCES, not EEXIST.
          FileUtils.mkdir_p(File.join(base, 'lib'))
          raise Errno::EACCES, to
        end
        original.call(from, to)
      end

      dir = manager.snapshot

      expect(dir).to eq("#{base}-01")
      expect(File.read(File.join(dir, lich_name))).to eq("# lich 5.22.0\n")
      expect(staging).to be_empty
    end

    it 're-raises an EACCES from publishing when nothing took the name' do
      allow(File).to receive(:rename).and_raise(Errno::EACCES)
      messages = capture_responses

      expect { manager.snapshot }.to raise_error(Errno::EACCES)

      expect(published).to be_empty
      expect(staging).to be_empty
      expect(messages.join("\n")).to include('No snapshot was saved')
    end

    it 'leaves out working directories a failed revert kept in LIB_DIR' do
      write(File.join(LIB_DIR, '.lich5-revert-old-abc123', 'version.rb'), "LICH_VERSION = '5.21.0'\n")
      write(File.join(LIB_DIR, '.lich5-revert-new-def456', 'common', 'util.rb'), "# util 5.20.0\n")
      write(File.join(LIB_DIR, '.hidden_user_file'), "keep\n")

      dir = manager.snapshot

      expect(Dir.children(File.join(dir, 'lib')).grep(/\A\.lich5-revert-/)).to be_empty
      expect(tree(File.join(dir, 'lib'))).to eq(tree(LIB_DIR).reject { |rel, _| rel.start_with?('.lich5-revert-') })
      expect(File.read(File.join(dir, 'lib', '.hidden_user_file'))).to eq("keep\n")
    end

    context 'when LIB_DIR contains symlinks (a developer linking lib/<x> into a checkout)' do
      let(:outside) { File.join(root, 'outside') }

      before do
        skip 'symlinks are not available on this platform' unless symlinks_supported?
        write(File.join(outside, 'big.rb'), "# outside\n")
      end

      it 'still publishes a snapshot when a link in LIB_DIR is dangling' do
        File.symlink(File.join(root, 'missing.rb'), File.join(LIB_DIR, 'dangling.rb'))

        dir = manager.snapshot

        expect(published).to eq([dir])
        expect(staging).to be_empty
        expect(File.readlink(File.join(dir, 'lib', 'dangling.rb'))).to eq(File.join(root, 'missing.rb'))
      end

      it 'keeps a linked directory as a link instead of copying its tree' do
        File.symlink(outside, File.join(LIB_DIR, 'linkdir'))

        dir = manager.snapshot

        expect(File.symlink?(File.join(dir, 'lib', 'linkdir'))).to be(true)
        expect(File.readlink(File.join(dir, 'lib', 'linkdir'))).to eq(outside)
      end

      it 'restores the links on revert' do
        File.symlink(outside, File.join(LIB_DIR, 'linkdir'))
        File.symlink(File.join(root, 'missing.rb'), File.join(LIB_DIR, 'dangling.rb'))
        manager.snapshot
        FileUtils.rm_f([File.join(LIB_DIR, 'linkdir'), File.join(LIB_DIR, 'dangling.rb')])
        install('5.23.0')

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.22.0'\n")
        expect(File.readlink(File.join(LIB_DIR, 'linkdir'))).to eq(outside)
        expect(File.readlink(File.join(LIB_DIR, 'dangling.rb'))).to eq(File.join(root, 'missing.rb'))
      end
    end

    # The client thread that runs ;lich5-update is killed when Lich shuts
    # down. Thread#kill runs ensure blocks but skips rescue clauses.
    context 'when the thread running it is killed part way through' do
      it 'removes its staging directory when killed while copying lib/' do
        kill_during(-> { manager.snapshot }, FileUtils, :cp_r) { true }

        expect(published).to be_empty
        expect(staging).to be_empty
      end

      it 'removes its staging directory when killed just after creating it' do
        kill_during(-> { manager.snapshot }, Dir, :mktmpdir, after: true) { |prefix, *| prefix == 'L5-staging-' }

        expect(published).to be_empty
        expect(staging).to be_empty
      end

      it 'keeps the snapshot when killed just after publishing it' do
        kill_during(-> { manager.snapshot }, File, :rename, after: true) { |_from, to| to.include?('L5-snapshot-') }

        expect(published.size).to eq(1)
        expect(File.read(File.join(published.first, 'lib', 'version.rb'))).to eq("LICH_VERSION = '5.22.0'\n")
        expect(staging).to be_empty
      end
    end

    it 'leaves only an invisible staging directory when the process is killed mid-copy' do
      skip 'fork is not available on this platform' unless Process.respond_to?(:fork)
      older = make_snapshot('2026-01-01-00-00-00', '5.21.0')
      reader, writer = IO.pipe

      pid = fork do
        reader.close
        # Die the hard way (no ensure, no at_exit) after lib/ is copied but
        # before the core scripts are, like a client closed mid-update.
        allow(FileUtils).to receive(:cp).and_wrap_original do |original, src, dest, **kwargs|
          if src.end_with?('.lic')
            writer.puts('killing')
            writer.flush
            Process.kill('KILL', Process.pid)
          end
          original.call(src, dest, **kwargs)
        end
        manager.snapshot
        writer.puts('finished')
        exit!(0)
      end
      writer.close
      Process.wait(pid)
      child_said = reader.read
      reader.close

      expect(child_said).to eq("killing\n")
      expect($?.termsig).to eq(Signal.list['KILL'])
      expect(published).to eq([older])
      expect(staging.size).to eq(1)
      expect(File.exist?(File.join(staging.first, 'lib', 'version.rb'))).to be(true)
      expect(Dir.exist?(File.join(staging.first, 'scripts'))).to be(true)
      expect(Dir.children(File.join(staging.first, 'scripts'))).to be_empty

      messages = capture_responses
      manager.revert

      expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
      expect(File.read(File.join(SCRIPT_DIR, 'go2.lic'))).to eq("# go2 5.21.0\n")
      expect(messages.join("\n")).to include('reverted to Lich5 version 5.21.0')
    end
  end

  describe '#revert' do
    before { install('5.22.0', extra_lib: { 'new_in_5_22.rb' => "# new\n" }) }

    it 'reports that there is nothing to restore when no snapshot exists' do
      before = live_state
      messages = capture_responses

      manager.revert

      expect(messages).to include('No prior Lich5 version found. Seek assistance.')
      expect(live_state).to eq(before)
    end

    it 'restores lib/, the snapshot\'s scripts and the launcher exactly' do
      dir = make_snapshot('2026-10-01-00-00-00', '5.21.0')
      write(File.join(dir, 'lib', 'nested', 'deep', 'file.rb'), "# deep\n")
      allow(Lich::Util::Update).to receive(:clear_branch_tracking)
      messages = capture_responses

      manager.revert

      expect(tree(LIB_DIR)).to eq(tree(File.join(dir, 'lib')))
      expect(File.read(File.join(SCRIPT_DIR, 'go2.lic'))).to eq("# go2 5.21.0\n")
      expect(File.read(File.join(SCRIPT_DIR, 'map.lic'))).to eq("# map 5.21.0\n")
      expect(File.read(File.join(SCRIPT_DIR, 'mine.lic'))).to eq("# user script\n")
      expect(File.read(File.join(LICH_DIR, lich_name))).to eq("# lich 5.21.0\n")
      expect(revert_temp_dirs).to be_empty
      expect(Lich::Util::Update).to have_received(:clear_branch_tracking)
      expect(messages).to include('Restoring Lich5 version 5.21.0 from:')
      expect(messages).to include('Lich5 has been reverted to Lich5 version 5.21.0')
    end

    it 'restores from the newest snapshot by name when every snapshot is complete' do
      make_snapshot('2026-09-01-00-00-00', '5.20.0')
      make_snapshot('2026-10-01-00-00-00', '5.21.0')

      manager.revert

      expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
    end

    context 'when snapshots of prerelease versions are newer than the last stable one' do
      # Each beta install snapshots the version it replaces, so after
      # 5.21.0 -> beta.0 -> beta.1 the newest snapshot holds beta.0.
      before do
        install('5.22.0-beta.1')
        allow(Lich::Util::Update).to receive(:clear_branch_tracking)
      end

      it 'restores the last installed stable release, not the previous beta' do
        stable = make_snapshot('2026-10-01-00-00-00', '5.21.0', staged: true)
        make_snapshot('2026-10-02-00-00-00', '5.22.0-beta.0', staged: true)
        messages = capture_responses

        manager.revert

        expect(tree(LIB_DIR)).to eq(tree(File.join(stable, 'lib')))
        expect(File.read(File.join(LICH_DIR, lich_name))).to eq("# lich 5.21.0\n")
        expect(File.read(File.join(SCRIPT_DIR, 'go2.lic'))).to eq("# go2 5.21.0\n")
        expect(messages).to include('Passing over a newer snapshot of prerelease versions (5.22.0-beta.0).')
        expect(messages).to include('Restoring Lich5 version 5.21.0 from:', "    #{stable}")
        expect(messages).to include('Lich5 has been reverted to Lich5 version 5.21.0')
      end

      it 'passes over every prerelease snapshot, however many betas were installed since' do
        make_snapshot('2026-09-01-00-00-00', '5.20.0', staged: true)
        make_snapshot('2026-10-01-00-00-00', '5.21.0', staged: true)
        make_snapshot('2026-10-02-00-00-00', '5.22.0-beta.0', staged: true)
        make_snapshot('2026-10-03-00-00-00', '5.22.0-beta.1', staged: true)
        make_snapshot('2026-10-04-00-00-00', '5.22.0-rc.1', staged: true)
        messages = capture_responses

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(messages).to include('Passing over 3 newer snapshots of prerelease versions (5.22.0-rc.1, 5.22.0-beta.1, 5.22.0-beta.0).')
      end

      it 'restores a stable snapshot that is newer than a prerelease one without mentioning it' do
        make_snapshot('2026-09-01-00-00-00', '5.21.0-beta.3', staged: true)
        make_snapshot('2026-10-01-00-00-00', '5.21.0', staged: true)
        messages = capture_responses

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(messages.grep(/Passing over/)).to be_empty
      end

      it 'says so and changes nothing when every snapshot is of a prerelease' do
        make_snapshot('2026-10-02-00-00-00', '5.22.0-beta.0', staged: true)
        make_snapshot('2026-10-03-00-00-00', '5.22.0-beta.1', staged: true)
        before = live_state
        messages = capture_responses

        manager.revert

        expect(live_state).to eq(before)
        expect(revert_temp_dirs).to be_empty
        expect(messages).to include('No snapshot of a stable Lich5 release was found, so nothing was changed.')
        expect(messages).to include("The snapshots in #{BACKUP_DIR} are all of prerelease versions (5.22.0-beta.1, 5.22.0-beta.0).")
        expect(messages.join("\n")).not_to include('has been reverted')
        expect(Lich::Util::Update).not_to have_received(:clear_branch_tracking)
      end

      it 'reads the version as text and never runs the snapshot\'s version.rb' do
        make_snapshot('2026-10-01-00-00-00', '5.21.0', staged: true)
        beta = make_snapshot('2026-10-02-00-00-00', '5.22.0-beta.0', staged: true)
        marker = File.join(root, 'version-rb-was-run')
        File.write(File.join(beta, 'lib', 'version.rb'), "File.write(#{marker.dump}, 'run')\nLICH_VERSION = '5.22.0-beta.0'\n")

        manager.revert

        expect(File.exist?(marker)).to be(false)
        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
      end

      it 'does not take a version that is not a version number for a stable release' do
        make_snapshot('2026-10-01-00-00-00', '5.21.0', staged: true)
        make_snapshot('2026-10-02-00-00-00', 'not a version', staged: true)

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
      end

      it 'still refuses on an incomplete snapshot between the prereleases and the stable one' do
        stable = make_snapshot('2026-10-01-00-00-00', '5.21.0', staged: true)
        bad = make_snapshot('2026-10-02-00-00-00', '5.21.1', omit: %i[version])
        make_snapshot('2026-10-03-00-00-00', '5.22.0-beta.0', staged: true)
        before = live_state
        messages = capture_responses

        manager.revert

        expect(live_state).to eq(before)
        expect(messages).to include('Passing over a newer snapshot of prerelease versions (5.22.0-beta.0).')
        expect(messages).to include('The newest snapshot that is not of a prerelease is incomplete, so nothing was changed:', "    #{bad}")
        expect(messages).to include('The next complete snapshot is Lich5 version 5.21.0:', "    #{stable}")
      end

      it 'says the incomplete snapshots are the newest after the prerelease ones it passed over' do
        make_snapshot('2026-10-01-00-00-00', '5.21.0', staged: true)
        make_snapshot('2026-10-02-00-00-00', '5.21.1', omit: %i[version])
        make_snapshot('2026-10-03-00-00-00', '5.21.2', omit: %i[lich])
        make_snapshot('2026-10-04-00-00-00', '5.22.0-beta.0', staged: true)
        messages = capture_responses

        manager.revert

        expect(messages).to include('The 2 newest snapshots that are not of a prerelease are incomplete, so nothing was changed:')
        expect(messages.grep(/\AThe (?:\d+ )?newest snapshots? (?:is|are) incomplete/)).to be_empty
      end

      it 'says so when a prerelease snapshot sits between two incomplete ones' do
        make_snapshot('2026-10-01-00-00-00', '5.21.0', staged: true)
        make_snapshot('2026-10-02-00-00-00', '5.21.1', omit: %i[version])
        make_snapshot('2026-10-03-00-00-00', '5.22.0-beta.0', staged: true)
        make_snapshot('2026-10-04-00-00-00', '5.21.2', omit: %i[lich])
        messages = capture_responses

        manager.revert

        expect(messages).to include('The 2 newest snapshots that are not of a prerelease are incomplete, so nothing was changed:')
        expect(messages.grep(/\AThe (?:\d+ )?newest snapshots? (?:is|are) incomplete/)).to be_empty
      end

      it 'never offers a prerelease snapshot as the next complete one' do
        make_snapshot('2026-10-01-00-00-00', '5.22.0-beta.0', staged: true)
        make_snapshot('2026-10-02-00-00-00', '5.21.1', omit: %i[version])
        messages = capture_responses

        manager.revert

        expect(messages).to include('No complete snapshot was found. Seek assistance.')
        expect(messages.join("\n")).not_to include('5.22.0-beta.0')
      end
    end

    it 'keeps a core script the snapshot does not contain instead of deleting it' do
      make_snapshot('2026-10-01-00-00-00', '5.21.0')
      write(File.join(SCRIPT_DIR, 'jinx.lic'), "# jinx 5.22.0\n")

      manager.revert

      expect(File.read(File.join(SCRIPT_DIR, 'jinx.lic'))).to eq("# jinx 5.22.0\n")
    end

    it 'keeps the live launcher\'s permissions' do
      skip 'POSIX modes only' if Gem.win_platform?
      make_snapshot('2026-10-01-00-00-00', '5.21.0')
      File.chmod(0o755, File.join(LICH_DIR, lich_name))
      File.chmod(0o600, File.join(BACKUP_DIR, 'L5-snapshot-2026-10-01-00-00-00', lich_name))

      manager.revert

      expect(File.stat(File.join(LICH_DIR, lich_name)).mode & 0o777).to eq(0o755)
    end

    context 'when lich.rbw is a symlink (a launcher linked into a checkout)' do
      let(:checkout) { File.join(root, 'checkout') }
      let(:target) { File.join(checkout, lich_name) }
      let(:live_lich) { File.join(LICH_DIR, lich_name) }

      before do
        skip 'symlinks are not available on this platform' unless symlinks_supported?
        make_snapshot('2026-10-01-00-00-00', '5.21.0')
        write(target, "# lich 5.22.0\n")
        File.delete(live_lich)
        File.symlink(target, live_lich)
      end

      def checkout_temp_dirs
        Dir.glob(File.join(checkout, '.lich5-revert-*'))
      end

      it 'restores the file the link points to and keeps the link, as an update writes through it' do
        manager.revert

        expect(File.symlink?(live_lich)).to be(true)
        expect(File.readlink(live_lich)).to eq(target)
        expect(File.read(target)).to eq("# lich 5.21.0\n")
        expect(revert_temp_dirs + checkout_temp_dirs).to be_empty
      end

      it 'keeps the permissions of the file the link points to' do
        skip 'POSIX modes only' if Gem.win_platform?
        File.chmod(0o750, target)

        manager.revert

        expect(File.stat(target).mode & 0o777).to eq(0o750)
      end

      it 'leaves the link and the file it points to as they were when the swap fails' do
        before = { lib: tree(LIB_DIR), scripts: tree(SCRIPT_DIR) }
        real_target = File.realpath(target) # /var vs /private/var on macOS
        allow(File).to receive(:rename).and_wrap_original do |original, from, to|
          raise Errno::EIO if to == real_target && from.include?('.lich5-revert-new-')

          original.call(from, to)
        end

        expect { manager.revert }.to raise_error(Errno::EIO)

        expect(File.readlink(live_lich)).to eq(target)
        expect(File.read(target)).to eq("# lich 5.22.0\n")
        expect(tree(LIB_DIR)).to eq(before[:lib])
        expect(tree(SCRIPT_DIR)).to eq(before[:scripts])
        expect(revert_temp_dirs + checkout_temp_dirs).to be_empty
      end

      it 'restores a snapshot when the install root is read-only and the launcher is linked out of it' do
        skip_unless_permissions_enforced
        File.chmod(0o555, LICH_DIR)

        manager.revert

        File.chmod(0o755, LICH_DIR)
        expect(File.read(target)).to eq("# lich 5.21.0\n")
        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
      end

      it 'replaces a dangling link with the snapshot\'s launcher so Lich can start' do
        File.delete(target)

        manager.revert

        expect(File.symlink?(live_lich)).to be(false)
        expect(File.read(live_lich)).to eq("# lich 5.21.0\n")
        expect(revert_temp_dirs).to be_empty
      end
    end

    it 'leaves a LICENSE directory and its contents alone across a snapshot and revert' do
      write(File.join(LICH_DIR, 'Gemfile'), "# Gemfile 5.22.0\n")
      write(File.join(LICH_DIR, 'LICENSE', 'notice.txt'), "# notice\n")
      manager.snapshot

      manager.revert

      expect(File.read(File.join(LICH_DIR, 'LICENSE', 'notice.txt'))).to eq("# notice\n")
      expect(File.read(File.join(LICH_DIR, 'Gemfile'))).to eq("# Gemfile 5.22.0\n")
    end

    it 'makes lib/ exactly the snapshot\'s lib/, hidden top-level files included' do
      dir = make_snapshot('2026-10-01-00-00-00', '5.21.0')
      write(File.join(LIB_DIR, '.hidden-after-snapshot'), "# hidden\n")

      manager.revert

      expect(tree(LIB_DIR)).to eq(tree(File.join(dir, 'lib')))
    end

    it 'ignores a newer plain file that matches the snapshot name pattern' do
      make_snapshot('2026-10-01-00-00-00', '5.21.0')
      write(File.join(BACKUP_DIR, 'L5-snapshot-2026-10-02-00-00-00.zip'), 'zip')

      manager.revert

      expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
    end

    it 'leaves a working directory an earlier failed revert kept for recovery in place' do
      make_snapshot('2026-10-01-00-00-00', '5.21.0')
      kept = File.join(LIB_DIR, '.lich5-revert-old-abc123')
      write(File.join(kept, 'version.rb'), "LICH_VERSION = '5.22.0'\n")

      manager.revert

      expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
      expect(File.read(File.join(kept, 'version.rb'))).to eq("LICH_VERSION = '5.22.0'\n")
      expect(revert_temp_dirs).to eq([kept])
    end

    context 'when the newest snapshot is incomplete' do
      let!(:complete) { make_snapshot('2026-10-01-00-00-00', '5.21.0') }

      {
        'has no lib/version.rb' => [%i[version], 'lib/version.rb is missing'],
        'has no launcher'       => [%i[lich], "#{File.basename($PROGRAM_NAME)} is missing"],
        'has no scripts/'       => [%i[scripts], 'scripts/ is missing'],
        'is empty'              => [%i[lich version lib scripts], 'lib/version.rb is missing']
      }.each do |description, (omit, problem)|
        it "refuses, names it and changes nothing when it #{description}" do
          bad = make_snapshot('2026-10-17-00-00-00', '5.22.0', omit: omit)
          before = live_state
          messages = capture_responses

          manager.revert

          expect(live_state).to eq(before)
          expect(revert_temp_dirs).to be_empty
          expect(messages).to include('The newest snapshot is incomplete, so nothing was changed:')
          expect(messages).to include("    #{bad}")
          expect(messages.grep(/^  - /).join).to include(problem)
          expect(messages).to include('The next complete snapshot is Lich5 version 5.21.0:')
          expect(messages).to include("    #{complete}")
          expect(messages.join("\n")).not_to include('has been reverted')
        end
      end

      it 'refuses when lib/version.rb does not declare LICH_VERSION (a truncated copy)' do
        bad = make_snapshot('2026-10-17-00-00-00', '5.22.0')
        File.write(File.join(bad, 'lib', 'version.rb'), '')
        before = live_state
        messages = capture_responses

        manager.revert

        expect(live_state).to eq(before)
        expect(messages).to include('  - lib/version.rb does not declare LICH_VERSION')
      end

      it 'restores the older snapshot once the user moves the incomplete one aside' do
        bad = make_snapshot('2026-10-17-00-00-00', '5.22.0', omit: %i[scripts])
        manager.revert
        FileUtils.remove_entry(bad)

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
      end
    end

    context 'when several incomplete snapshots are stacked above a complete one' do
      # Older Lich versions left one empty L5-snapshot-* directory per failed
      # snapshot attempt, e.g. a --home without lich.rbw failing every time.
      let!(:complete) { make_snapshot('2026-10-01-00-00-00', '5.21.0') }
      let!(:stacked) do
        %w[10 11 12].map do |day|
          make_snapshot("2026-10-#{day}-00-00-00", '5.22.0', omit: %i[lich version lib scripts])
        end
      end

      it 'names every one of them and changes nothing' do
        before = live_state
        messages = capture_responses

        manager.revert

        expect(live_state).to eq(before)
        expect(revert_temp_dirs).to be_empty
        expect(messages).to include('The 3 newest snapshots are incomplete, so nothing was changed:')
        stacked.each { |dir| expect(messages).to include("    #{dir}") }
        expect(messages).to include('They were most likely left by snapshots that were interrupted.')
        expect(messages).to include('The next complete snapshot is Lich5 version 5.21.0:')
        expect(messages).to include("    #{complete}")
        expect(messages).to include('To revert to it, move or delete all 3 incomplete directories above,')
        expect(messages.join("\n")).not_to include('has been reverted')
      end

      it 'restores the complete snapshot after the user removes every listed directory' do
        messages = capture_responses
        manager.revert
        listed = messages.grep(/\A    /).map(&:strip) - [complete]
        listed.each { |dir| FileUtils.remove_entry(dir) }

        manager.revert

        expect(listed).to match_array(stacked)
        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
      end

      it 'does not list an incomplete snapshot older than the complete one' do
        older = make_snapshot('2026-09-01-00-00-00', '5.20.0', omit: %i[scripts])
        messages = capture_responses

        manager.revert

        expect(messages).not_to include("    #{older}")
      end
    end

    context 'when an older Lich saved the snapshot with --lib-dir (files under its own name)' do
      let(:legacy_name) { File.basename(LIB_DIR) }

      # Older versions ran mkdir_p(<snap>/lib) then cp_r(LIB_DIR, <snap>),
      # so the files land in <snap>/<LIB_DIR name>/ and lib/ stays empty.
      def make_legacy_snapshot(stamp, version, omit: [], empty_lib: true)
        dir = make_snapshot(stamp, version, omit: %i[version lib] + omit)
        FileUtils.mkdir_p(File.join(dir, 'lib')) if empty_lib
        write(File.join(dir, legacy_name, 'version.rb'), "LICH_VERSION = '#{version}'\n")
        write(File.join(dir, legacy_name, 'common', 'util.rb'), "# util #{version}\n")
        dir
      end

      it 'refuses it and says to rename the directory instead of blaming an interruption' do
        expect(legacy_name).not_to eq('lib')
        dir = make_legacy_snapshot('2026-10-17-00-00-00', '5.21.0')
        before = live_state
        messages = capture_responses

        manager.revert

        expect(live_state).to eq(before)
        expect(messages).to include("    #{dir}")
        expect(messages).to include('  - lib/version.rb is missing')
        expect(messages).to include("  - an older Lich saved this --lib-dir snapshot's files in #{legacy_name}/; " \
                                    "to use it, delete the empty lib/ in it, then rename #{legacy_name}/ to lib/")
        expect(messages.grep(/interrupted/)).to be_empty
      end

      it 'restores it once the steps in the hint are followed literally' do
        dir = make_legacy_snapshot('2026-10-17-00-00-00', '5.21.0')
        Dir.rmdir(File.join(dir, 'lib')) # "delete the empty lib/"; raises if it is not empty
        File.rename(File.join(dir, legacy_name), File.join(dir, 'lib'))

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(File.read(File.join(LIB_DIR, 'common', 'util.rb'))).to eq("# util 5.21.0\n")
      end

      it 'only says to rename when the snapshot has no lib/ at all, and that alone makes it restorable' do
        dir = make_legacy_snapshot('2026-10-17-00-00-00', '5.21.0', empty_lib: false)
        messages = capture_responses

        manager.revert

        expect(messages).to include("  - an older Lich saved this --lib-dir snapshot's files in #{legacy_name}/; " \
                                    "to use it, rename #{legacy_name}/ to lib/")
        expect(messages.grep(/delete the empty/)).to be_empty

        File.rename(File.join(dir, legacy_name), File.join(dir, 'lib'))
        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
      end

      {
        'scripts/ is missing' => :scripts,
        'lich.rbw is missing' => :lich
      }.each do |problem, part|
        it "gives no rename hint and blames an interruption when #{problem} too" do
          dir = make_legacy_snapshot('2026-10-17-00-00-00', '5.21.0', omit: [part])
          before = live_state
          messages = capture_responses

          manager.revert

          expect(live_state).to eq(before)
          expect(messages).to include("    #{dir}", "  - #{problem.sub('lich.rbw', lich_name)}")
          expect(messages.grep(/rename/)).to be_empty
          expect(messages).to include('It was most likely left by a snapshot that was interrupted.')
        end
      end

      it 'gives no rename hint when lib/ in the snapshot is not empty' do
        dir = make_legacy_snapshot('2026-10-17-00-00-00', '5.21.0')
        write(File.join(dir, 'lib', 'common', 'util.rb'), "# util 5.21.0\n")
        messages = capture_responses

        manager.revert

        expect(messages).to include("    #{dir}", '  - lib/version.rb is missing')
        expect(messages.grep(/rename/)).to be_empty
        expect(messages).to include('It was most likely left by a snapshot that was interrupted.')
      end

      # Renaming alone would leave such a snapshot refused for scripts/,
      # with the last core script it has possibly cut short.
      it 'gives no rename hint and blames an interruption when its last core script is empty' do
        dir = make_legacy_snapshot('2026-10-17-00-00-00', '5.21.0')
        File.write(File.join(dir, 'scripts', 'map.lic'), '')
        before = live_state
        messages = capture_responses

        manager.revert

        expect(live_state).to eq(before)
        expect(messages).to include("    #{dir}", '  - lib/version.rb is missing', '  - scripts/map.lic is empty')
        expect(messages.grep(/rename|copy them|delete them/)).to be_empty
        expect(messages).to include('It was most likely left by a snapshot that was interrupted.')
      end

      # Renaming would leave only problems that may also mean the snapshot
      # is complete, so it gets the rename hint and theirs, and is not
      # blamed on an interruption.
      {
        'stops before an installed core script'    => {
          cut: ->(dir) { File.delete(File.join(dir, 'scripts', 'map.lic')) },
          problem: /\A  - scripts\/ ends at go2\.lic and has none of the installed core scripts after it \(map\.lic\)/,
          hint: /copy them from/,
          follow: ->(dir) { FileUtils.cp(File.join(SCRIPT_DIR, 'map.lic'), File.join(dir, 'scripts', 'map.lic')) },
          map: '# map 5.22.0'
        },
        'has an empty core script before its last' => {
          cut: ->(dir) { File.write(File.join(dir, 'scripts', 'go2.lic'), '') },
          problem: /\A  - scripts\/go2\.lic is empty: either it was empty when the snapshot was taken/,
          hint: /delete them from its scripts/,
          follow: ->(dir) { File.delete(File.join(dir, 'scripts', 'go2.lic')) },
          map: '# map 5.21.0'
        }
      }.each do |layout, c|
        it "gives the rename hint and the doubt hint, without blaming an interruption, when its scripts/ #{layout}" do
          dir = make_legacy_snapshot('2026-10-17-00-00-00', '5.21.0')
          c[:cut].call(dir)
          before = live_state
          messages = capture_responses

          manager.revert

          expect(live_state).to eq(before)
          expect(messages).to include("    #{dir}", '  - lib/version.rb is missing')
          expect(messages).to include("  - an older Lich saved this --lib-dir snapshot's files in #{legacy_name}/; " \
                                      "to use it, delete the empty lib/ in it, then rename #{legacy_name}/ to lib/")
          expect(messages.grep(c[:problem]).size).to eq(1)
          expect(messages.grep(c[:hint]).size).to eq(1)
          expect(messages.grep(/most likely left by/)).to be_empty
        end

        it "restores it once both hints are followed when its scripts/ #{layout}" do
          dir = make_legacy_snapshot('2026-10-17-00-00-00', '5.21.0')
          c[:cut].call(dir)
          Dir.rmdir(File.join(dir, 'lib'))
          File.rename(File.join(dir, legacy_name), File.join(dir, 'lib'))
          c[:follow].call(dir)

          manager.revert

          expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
          expect(File.read(File.join(SCRIPT_DIR, 'map.lic'))).to eq("#{c[:map]}\n")
        end
      end

      it 'still blames an interruption for the other directories when both kinds are listed' do
        legacy = make_legacy_snapshot('2026-10-16-00-00-00', '5.21.0')
        broken = make_snapshot('2026-10-17-00-00-00', '5.22.0', omit: %i[scripts])
        messages = capture_responses

        manager.revert

        expect(messages).to include('The 2 newest snapshots are incomplete, so nothing was changed:')
        expect(messages).to include("    #{legacy}", "    #{broken}")
        expect(messages).to include('The ones without a hint were most likely left by snapshots that were interrupted.')
      end

      it 'gives no rename hint when LIB_DIR is named lib' do
        dir = make_snapshot('2026-10-17-00-00-00', '5.21.0', omit: %i[version])
        write(File.join(dir, 'other', 'version.rb'), "LICH_VERSION = '5.21.0'\n")
        stub_const('LIB_DIR', File.join(root, 'live', 'lib'))
        install('5.22.0')
        messages = capture_responses

        manager.revert

        expect(messages.grep(/rename/)).to be_empty
        expect(messages).to include('It was most likely left by a snapshot that was interrupted.')
      end
    end

    it 'names every incomplete snapshot when none is complete' do
      first = make_snapshot('2026-10-16-00-00-00', '5.22.0', omit: %i[scripts])
      second = make_snapshot('2026-10-17-00-00-00', '5.22.0', omit: %i[lich])
      messages = capture_responses

      manager.revert

      expect(messages).to include('The 2 newest snapshots are incomplete, so nothing was changed:')
      expect(messages.index("    #{second}")).to be < messages.index("    #{first}")
      expect(messages).to include('No complete snapshot was found. Seek assistance.')
    end

    it 'says no complete snapshot exists when the only one is incomplete' do
      make_snapshot('2026-10-17-00-00-00', '5.22.0', omit: %i[version scripts])
      before = live_state
      messages = capture_responses

      manager.revert

      expect(live_state).to eq(before)
      expect(messages).to include('No complete snapshot was found. Seek assistance.')
    end

    it 'leaves the install untouched when the snapshot cannot be fully copied' do
      skip_unless_permissions_enforced
      dir = make_snapshot('2026-10-01-00-00-00', '5.21.0')
      write(File.join(dir, 'lib', 'zz_locked.rb'), "# locked\n")
      File.chmod(0o000, File.join(dir, 'lib', 'zz_locked.rb'))
      before = live_state
      messages = capture_responses

      expect { manager.revert }.to raise_error(Errno::EACCES)

      expect(live_state).to eq(before)
      expect(revert_temp_dirs).to be_empty
      expect(messages).to include('Nothing was changed.')
    end

    it 'undoes every rename when one fails part way through the swap' do
      make_snapshot('2026-10-01-00-00-00', '5.21.0')
      before = live_state
      live_lich = File.join(LICH_DIR, lich_name)
      allow(File).to receive(:rename).and_wrap_original do |original, from, to|
        raise Errno::EACCES, to if to == live_lich && from.include?('.lich5-revert-new-')

        original.call(from, to)
      end
      messages = capture_responses

      expect { manager.revert }.to raise_error(Errno::EACCES)

      expect(live_state).to eq(before)
      expect(revert_temp_dirs).to be_empty
      expect(messages).to include('Every change was undone; your installation is as it was.')
    end

    it 'keeps and names the working directories when the undo also fails' do
      make_snapshot('2026-10-01-00-00-00', '5.21.0')
      live_version = File.join(LIB_DIR, 'version.rb')
      allow(File).to receive(:rename).and_wrap_original do |original, from, to|
        raise Errno::EACCES, to if to.end_with?('scripts/go2.lic') && from.include?('.lich5-revert-new-')
        raise Errno::EACCES, to if to == live_version && from.include?('.lich5-revert-old-')

        original.call(from, to)
      end
      messages = capture_responses

      expect { manager.revert }.to raise_error(Errno::EACCES)

      kept = revert_temp_dirs
      expect(kept).not_to be_empty
      old_lib = kept.find { |path| path.start_with?(LIB_DIR) && path.include?('-old-') }
      expect(File.read(File.join(old_lib, 'version.rb'))).to eq("LICH_VERSION = '5.22.0'\n")
      expect(messages).to include('Some changes could not be undone. Your previous files are kept in:')
      kept.each { |path| expect(messages).to include("    #{path}") }
    end

    # A snapshot this version published was copied in full, so a core
    # script it lacks was not installed when it was taken.
    context 'when the snapshot lacks core scripts that are installed' do
      it 'restores it, keeps them and names them as kept at the current version' do
        dir = make_snapshot('2026-10-01-00-00-00', '5.21.0', omit: %i[scripts], staged: true)
        FileUtils.mkdir_p(File.join(dir, 'scripts'))
        write(File.join(SCRIPT_DIR, 'jinx.lic'), "# jinx 5.22.0\n")
        messages = capture_responses

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(File.read(File.join(SCRIPT_DIR, 'go2.lic'))).to eq("# go2 5.22.0\n")
        expect(File.read(File.join(SCRIPT_DIR, 'jinx.lic'))).to eq("# jinx 5.22.0\n")
        expect(messages).to include('These core scripts are not in the snapshot and were kept at the current version:')
        expect(messages).to include('    go2.lic jinx.lic map.lic')
        expect(messages.grep(/mine\.lic/)).to be_empty
      end

      it 'names only the ones missing when the snapshot has some of them' do
        dir = make_snapshot('2026-10-01-00-00-00', '5.21.0', staged: true)
        File.delete(File.join(dir, 'scripts', 'map.lic'))
        messages = capture_responses

        manager.revert

        expect(File.read(File.join(SCRIPT_DIR, 'go2.lic'))).to eq("# go2 5.21.0\n")
        expect(File.read(File.join(SCRIPT_DIR, 'map.lic'))).to eq("# map 5.22.0\n")
        expect(messages).to include('    map.lic')
      end

      it 'says nothing about kept scripts when the snapshot has every installed core script' do
        make_snapshot('2026-10-01-00-00-00', '5.21.0')
        messages = capture_responses

        manager.revert

        expect(messages.grep(/kept at the current version/)).to be_empty
      end

      it 'does not claim scripts were kept when the revert fails' do
        dir = make_snapshot('2026-10-01-00-00-00', '5.21.0', omit: %i[scripts], staged: true)
        FileUtils.mkdir_p(File.join(dir, 'scripts'))
        allow(File).to receive(:rename).and_wrap_original do |original, from, to|
          raise Errno::EACCES, to if to == File.join(LICH_DIR, lich_name) && from.include?('.lich5-revert-new-')

          original.call(from, to)
        end
        messages = capture_responses

        expect { manager.revert }.to raise_error(Errno::EACCES)

        expect(messages.grep(/kept at the current version/)).to be_empty
      end
    end

    # Older Lich versions copied straight into L5-snapshot-<DATE-TIME>,
    # the core scripts last and one at a time in CORE_SCRIPTS order (go2.lic
    # before jinx.lic before map.lic), so one interrupted while copying them
    # left the rest out and the last one possibly cut short.
    context 'when an older Lich was interrupted while copying the core scripts' do
      let!(:complete) { make_snapshot('2026-10-01-00-00-00', '5.20.0') }

      let(:hint) do
        '  - if the scripts named above were not installed when it was taken, it is complete; ' \
          "to use it, copy them from #{SCRIPT_DIR} into its scripts/ (a revert would leave them as they are anyway)"
      end

      let(:empty_hint) do
        '  - if the scripts named above as empty were also empty when it was taken, it is complete; ' \
          'to use it, delete them from its scripts/ (a revert then leaves the installed ones as they are)'
      end

      # With +interrupted+ the refusal blames an interruption; without it
      # the snapshot may be complete, so it gives +hints+ instead.
      def refuses(bad, problem, interrupted:, hints: [hint])
        before = live_state
        messages = capture_responses

        manager.revert

        expect(live_state).to eq(before)
        expect(revert_temp_dirs).to be_empty
        expect(messages).to include('The newest snapshot is incomplete, so nothing was changed:')
        expect(messages).to include("    #{bad}")
        expect(messages).to include("  - #{problem}")
        if interrupted
          expect(messages).to include('It was most likely left by a snapshot that was interrupted.')
          expect(messages).not_to include(hint, empty_hint)
        else
          expect(messages.grep(/most likely left by/)).to be_empty
          expect(messages).to include(*hints)
          ([hint, empty_hint] - hints).each { |other| expect(messages).not_to include(other) }
        end
        expect(messages).to include('The next complete snapshot is Lich5 version 5.20.0:')
        expect(messages.join("\n")).not_to include('has been reverted')
        messages
      end

      context 'when no complete snapshot is left' do
        let(:hinted_end) { 'No complete snapshot was found. If a hint above applies, follow it; otherwise seek assistance.' }

        before { FileUtils.rm_rf(complete) }

        def cut_off_snapshot(stamp)
          make_snapshot(stamp, '5.21.0').tap { |dir| File.delete(File.join(dir, 'scripts', 'map.lic')) }
        end

        it 'points at the hint instead of only saying to seek assistance' do
          cut_off_snapshot('2026-10-17-00-00-00')
          messages = capture_responses

          manager.revert

          expect(messages).to include(hint, hinted_end)
          expect(messages).not_to include('No complete snapshot was found. Seek assistance.')
        end

        it 'only says to seek assistance when a newer snapshot was interrupted' do
          cut_off_snapshot('2026-10-16-00-00-00')
          make_snapshot('2026-10-17-00-00-00', '5.22.0', omit: %i[lich])
          messages = capture_responses

          manager.revert

          expect(messages).to include(hint, 'No complete snapshot was found. Seek assistance.')
          expect(messages).not_to include(hinted_end)
        end

        it 'points at the hint when the hinted snapshot is newer than the interrupted one' do
          make_snapshot('2026-10-16-00-00-00', '5.20.0', omit: %i[lich])
          cut_off_snapshot('2026-10-17-00-00-00')
          messages = capture_responses

          manager.revert

          expect(messages).to include(hint, hinted_end)
          expect(messages).not_to include('No complete snapshot was found. Seek assistance.')
        end
      end

      it 'refuses one whose scripts/ is empty although core scripts are installed' do
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0', omit: %i[scripts])
        FileUtils.mkdir_p(File.join(bad, 'scripts'))

        refuses(bad, 'scripts/ has none of the installed core scripts (go2.lic map.lic): ' \
                     'either copying them stopped early, or they were not installed when it was taken',
                interrupted: false)
      end

      # Nothing on disk tells a copy that stopped before map.lic and
      # version.lic from a snapshot taken before they were installed.
      it 'refuses one that stops before an installed core script, naming both causes and the copy hint' do
        write(File.join(SCRIPT_DIR, 'version.lic'), "# version 5.22.0\n")
        write(File.join(complete, 'scripts', 'version.lic'), "# version 5.20.0\n")
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0')
        File.delete(File.join(bad, 'scripts', 'map.lic'))

        refuses(bad, 'scripts/ ends at go2.lic and has none of the installed core scripts after it ' \
                     '(map.lic version.lic): either copying them stopped early and go2.lic may be cut short, ' \
                     'or they were not installed when it was taken',
                interrupted: false)
      end

      it 'restores that snapshot once the user copies the named scripts in, as the hint says' do
        write(File.join(SCRIPT_DIR, 'version.lic'), "# version 5.22.0\n")
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0')
        File.delete(File.join(bad, 'scripts', 'map.lic'))
        manager.revert
        %w[map.lic version.lic].each { |file| FileUtils.cp(File.join(SCRIPT_DIR, file), File.join(bad, 'scripts', file)) }

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(File.read(File.join(SCRIPT_DIR, 'go2.lic'))).to eq("# go2 5.21.0\n")
        expect(File.read(File.join(SCRIPT_DIR, 'map.lic'))).to eq("# map 5.22.0\n")
        expect(File.read(File.join(SCRIPT_DIR, 'version.lic'))).to eq("# version 5.22.0\n")
      end

      # multi.lic joined CORE_SCRIPTS between map.lic and repository.lic. A
      # snapshot an older Lich copied in full ends at version.lic without it,
      # and must still restore once multi.lic is installed; placed after
      # version.lic, it would make every such snapshot look cut short.
      it 'restores an older full snapshot taken before multi.lic became a core script' do
        write(File.join(SCRIPT_DIR, 'version.lic'), "# version 5.22.0\n")
        write(File.join(SCRIPT_DIR, 'multi.lic'), "# multi 2.0.0\n")
        old = make_snapshot('2026-10-17-00-00-00', '5.21.0')
        write(File.join(old, 'scripts', 'version.lic'), "# version 5.21.0\n")

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(File.read(File.join(SCRIPT_DIR, 'version.lic'))).to eq("# version 5.21.0\n")
        expect(File.read(File.join(SCRIPT_DIR, 'multi.lic'))).to eq("# multi 2.0.0\n")
      end

      it 'refuses one with an empty core script' do
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0')
        File.write(File.join(bad, 'scripts', 'map.lic'), '')

        refuses(bad, 'scripts/map.lic is empty', interrupted: true)
      end

      it 'blames an interruption and gives no copy hint when the last core script it has is empty' do
        write(File.join(SCRIPT_DIR, 'version.lic'), "# version 5.22.0\n")
        write(File.join(complete, 'scripts', 'version.lic'), "# version 5.20.0\n")
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0')
        File.write(File.join(bad, 'scripts', 'map.lic'), '')

        messages = refuses(bad, 'scripts/map.lic is empty', interrupted: true)

        expect(messages.grep(/\A  - scripts\/ ends at map\.lic .*\(version\.lic\)/).size).to eq(1)
      end

      # A copy in CORE_SCRIPTS order can only leave the last script it
      # reached empty, but Lich versions from September 2023 to May 2024 copied
      # map.lic after version.lic, so an empty one before the last is
      # either an interrupted copy or a script that was empty then.
      it 'refuses one with an empty core script before the last one it has, naming both causes' do
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0')
        File.write(File.join(bad, 'scripts', 'go2.lic'), '')

        refuses(bad, 'scripts/go2.lic is empty: either it was empty when the snapshot was taken, ' \
                     'or copying it was interrupted',
                interrupted: false, hints: [empty_hint])
      end

      it 'refuses one whose map.lic is empty although version.lic, which older Lich copied before it, is there' do
        write(File.join(SCRIPT_DIR, 'version.lic'), "# version 5.22.0\n")
        write(File.join(complete, 'scripts', 'version.lic'), "# version 5.20.0\n")
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0')
        write(File.join(bad, 'scripts', 'version.lic'), "# version 5.21.0\n")
        File.write(File.join(bad, 'scripts', 'map.lic'), '')

        refuses(bad, 'scripts/map.lic is empty: either it was empty when the snapshot was taken, ' \
                     'or copying it was interrupted',
                interrupted: false, hints: [empty_hint])
      end

      it 'restores that snapshot once the user deletes the empty script, as the hint says' do
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0')
        File.write(File.join(bad, 'scripts', 'go2.lic'), '')
        manager.revert
        File.delete(File.join(bad, 'scripts', 'go2.lic'))
        messages = capture_responses

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(File.read(File.join(SCRIPT_DIR, 'go2.lic'))).to eq("# go2 5.22.0\n")
        expect(File.read(File.join(SCRIPT_DIR, 'map.lic'))).to eq("# map 5.21.0\n")
        expect(messages).to include('    go2.lic')
      end

      it 'gives both hints when an empty core script and a missing tail are its only problems' do
        write(File.join(SCRIPT_DIR, 'version.lic'), "# version 5.22.0\n")
        write(File.join(complete, 'scripts', 'version.lic'), "# version 5.20.0\n")
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0')
        File.write(File.join(bad, 'scripts', 'go2.lic'), '')

        messages = refuses(bad, 'scripts/go2.lic is empty: either it was empty when the snapshot was taken, ' \
                                'or copying it was interrupted',
                           interrupted: false, hints: [empty_hint, hint])

        expect(messages.grep(/\A  - scripts\/ ends at map\.lic .*\(version\.lic\)/).size).to eq(1)
      end

      it 'counts only the snapshots without a hint as interrupted when both kinds are listed' do
        tail = make_snapshot('2026-10-16-00-00-00', '5.21.0', omit: %i[scripts])
        FileUtils.mkdir_p(File.join(tail, 'scripts'))
        broken = make_snapshot('2026-10-17-00-00-00', '5.22.0', omit: %i[lich])
        messages = capture_responses

        manager.revert

        expect(messages).to include('The 2 newest snapshots are incomplete, so nothing was changed:')
        expect(messages).to include("    #{tail}", "    #{broken}", hint)
        expect(messages).to include('The ones without a hint were most likely left by snapshots that were interrupted.')
      end

      it 'restores the complete snapshot once the user removes the cut-off one' do
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0', omit: %i[scripts])
        FileUtils.mkdir_p(File.join(bad, 'scripts'))
        manager.revert
        FileUtils.remove_entry(bad)

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.20.0'\n")
        expect(File.read(File.join(SCRIPT_DIR, 'map.lic'))).to eq("# map 5.20.0\n")
      end

      it 'restores one that lacks a core script between two it has, keeping that script' do
        write(File.join(SCRIPT_DIR, 'jinx.lic'), "# jinx 5.22.0\n")
        make_snapshot('2026-10-17-00-00-00', '5.21.0')
        messages = capture_responses

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(File.read(File.join(SCRIPT_DIR, 'map.lic'))).to eq("# map 5.21.0\n")
        expect(File.read(File.join(SCRIPT_DIR, 'jinx.lic'))).to eq("# jinx 5.22.0\n")
        expect(messages).to include('    jinx.lic')
      end

      it 'restores one whose missing core scripts are not installed now either' do
        File.delete(File.join(SCRIPT_DIR, 'map.lic'))
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0')
        File.delete(File.join(bad, 'scripts', 'map.lic'))
        messages = capture_responses

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(messages.grep(/kept at the current version/)).to be_empty
      end

      it 'accepts the same layouts from a snapshot this version published' do
        dir = make_snapshot('2026-10-17-00-00-00', '5.21.0', staged: true)
        File.delete(File.join(dir, 'scripts', 'map.lic'))
        messages = capture_responses

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(File.read(File.join(SCRIPT_DIR, 'map.lic'))).to eq("# map 5.22.0\n")
        expect(messages).to include('    map.lic')
      end

      it 'names the problem alongside a missing lib/version.rb' do
        bad = make_snapshot('2026-10-17-00-00-00', '5.21.0', omit: %i[version scripts])
        FileUtils.mkdir_p(File.join(bad, 'scripts'))
        messages = capture_responses

        manager.revert

        problems = messages.grep(/^  - /)
        expect(problems).to include('  - lib/version.rb is missing')
        expect(problems.grep(/copying them stopped early/).size).to eq(1)
        expect(problems).not_to include(hint)
        expect(messages).to include('It was most likely left by a snapshot that was interrupted.')
      end
    end

    # The client thread that runs ;lich5-update is killed when Lich shuts
    # down (e.g. the game connection drops). Thread#kill runs ensure blocks
    # but skips rescue clauses.
    context 'when the thread running it is killed part way through' do
      before { make_snapshot('2026-10-01-00-00-00', '5.21.0') }

      def kill_revert_at(mod, meth, then_raise_when: nil, &park_if)
        kill_during(-> { manager.revert }, mod, meth, then_raise_when: then_raise_when, &park_if)
      end

      it 'undoes every rename when killed during the swap' do
        before = live_state
        renames = 0
        messages = capture_responses

        kill_revert_at(File, :rename) { (renames += 1) == 3 }

        expect(live_state).to eq(before)
        expect(revert_temp_dirs).to be_empty
        expect(messages).to include('Revert was interrupted while swapping files in.')
        expect(messages).to include('Every change was undone; your installation is as it was.')
        expect(messages).not_to include('Lich5 has been reverted to Lich5 version 5.21.0')
      end

      it 'undoes the swap when killed just before the last rename' do
        before = live_state
        live_lich = File.join(LICH_DIR, lich_name)

        kill_revert_at(File, :rename) { |from, to| to == live_lich && from.include?('.lich5-revert-new-') }

        expect(live_state).to eq(before)
        expect(revert_temp_dirs).to be_empty
      end

      it 'finishes the undo even if interrupted again while undoing' do
        before = live_state
        renames = 0
        live_version = File.join(LIB_DIR, 'version.rb')

        kill_revert_at(File, :rename,
                       then_raise_when: ->(from, to) { to == live_version && from.include?('.lich5-revert-old-') }) do
          (renames += 1) == 4
        end

        expect(live_state).to eq(before)
        expect(revert_temp_dirs).to be_empty
      end

      it 'removes its working directories when killed while copying the snapshot' do
        before = live_state
        messages = capture_responses

        kill_revert_at(FileUtils, :cp) { |_from, to| to.end_with?(lich_name) && to.include?('.lich5-revert-new-') }

        expect(live_state).to eq(before)
        expect(revert_temp_dirs).to be_empty
        expect(messages).to include('Revert was interrupted while copying the snapshot.')
        expect(messages).to include('Nothing was changed.')
      end

      it 'removes all its working directories when killed while removing them after the swap' do
        snapshot_lib = tree(File.join(BACKUP_DIR, 'L5-snapshot-2026-10-01-00-00-00', 'lib'))

        kill_revert_at(FileUtils, :rm_rf) { |path| File.basename(path).start_with?('.lich5-revert-') }

        expect(tree(LIB_DIR)).to eq(snapshot_lib)
        expect(File.read(File.join(LICH_DIR, lich_name))).to eq("# lich 5.21.0\n")
        expect(revert_temp_dirs).to be_empty
      end
    end

    context 'when another revert on the same installation is running' do
      let(:lock_path) { revert_lock_path }
      let(:refusal) { 'Another revert, a snapshot or an update is running on this installation. Nothing was changed.' }

      before { make_snapshot('2026-10-01-00-00-00', '5.21.0') }

      it 'changes nothing and says so while the lock is held' do
        before = live_state
        messages = capture_responses

        hold_revert_lock(File::LOCK_EX) { manager.revert }

        expect(live_state).to eq(before)
        expect(revert_temp_dirs).to be_empty
        expect(messages).to include(refusal)
        expect(messages).not_to include('Restoring Lich5 version 5.21.0 from:')
      end

      it 'changes nothing while a snapshot holds the lock' do
        before = live_state
        messages = capture_responses

        hold_revert_lock(File::LOCK_EX) { manager.revert }

        expect(live_state).to eq(before)
        expect(messages).to include(refusal)
      end

      it 'refuses while a revert in another process is part way through swapping files' do
        skip 'needs fork' unless Process.respond_to?(:fork)
        paused_r, paused_w = IO.pipe
        resume_r, resume_w = IO.pipe
        result_r, result_w = IO.pipe
        pid = fork do
          [paused_r, resume_w, result_r].each(&:close)
          first = described_class.new
          first.define_singleton_method(:respond) { |*| nil }
          move = first.method(:move_entry)
          paused = false
          # Stops after the first rename of the swap, with the live lib/
          # half moved out, until the parent says to go on.
          first.define_singleton_method(:move_entry) do |from, to, journal|
            move.call(from, to, journal)
            next if paused

            paused = true
            paused_w.write('p')
            paused_w.flush
            resume_r.read(1)
          end
          status = begin
            first.revert
            'ok'
          rescue StandardError => e
            "#{e.class}: #{e.message}"
          end
          result_w.write(status)
          result_w.close
          exit!(0)
        end
        [paused_w, resume_r, result_w].each(&:close)
        begin
          expect(paused_r.wait_readable(30)).to be_truthy
          expect(paused_r.read(1)).to eq('p')
          messages = capture_responses

          manager.revert

          expect(messages).to include(refusal)
          resume_w.write('g')
          resume_w.close
          expect(result_r.read).to eq('ok')
        ensure
          resume_w.close unless resume_w.closed?
          Process.wait(pid)
        end

        expect(tree(LIB_DIR)).to eq(tree(File.join(BACKUP_DIR, 'L5-snapshot-2026-10-01-00-00-00', 'lib')))
        expect(File.read(File.join(LICH_DIR, lich_name))).to eq("# lich 5.21.0\n")
        expect(revert_temp_dirs).to be_empty
      end

      it 'releases the lock when it finishes and when it fails' do
        manager.revert
        expect(revert_lock_free?).to be(true)

        install('5.22.0')
        allow(File).to receive(:rename).and_wrap_original do |original, from, to|
          raise Errno::EACCES, to if to == File.join(LICH_DIR, lich_name) && from.include?('.lich5-revert-new-')

          original.call(from, to)
        end
        expect { manager.revert }.to raise_error(Errno::EACCES)
        expect(revert_lock_free?).to be(true)
      end

      it 'creates BACKUP_DIR for the lock and still reports when there is no snapshot' do
        FileUtils.rm_rf(BACKUP_DIR)
        messages = capture_responses

        manager.revert

        expect(messages).to include('No prior Lich5 version found. Seek assistance.')
        expect(File.file?(lock_path)).to be(true)
      end

      it 'runs without the lock when the filesystem does not support flock' do
        allow(File).to receive(:open).and_wrap_original do |original, *args, **kwargs, &block|
          file = original.call(*args, **kwargs)
          allow(file).to receive(:flock).and_raise(Errno::ENOLCK) if args.first == lock_path
          next file unless block

          begin
            block.call(file)
          ensure
            file.close
          end
        end
        messages = capture_responses

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(messages.grep(/continuing without the lock/)).not_to be_empty
      end

      it 'runs without the lock when the lock file cannot be created' do
        skip_unless_permissions_enforced
        File.chmod(0o555, BACKUP_DIR)
        messages = capture_responses

        manager.revert

        expect(File.read(File.join(LIB_DIR, 'version.rb'))).to eq("LICH_VERSION = '5.21.0'\n")
        expect(messages.grep(/Could not create the revert lock file/)).not_to be_empty
        expect(File.exist?(lock_path)).to be(false)
      end
    end
  end

  context 'when Windows briefly refuses a rename (a scanner holding a file open)' do
    let(:delays) { described_class::RENAME_RETRY_DELAYS }
    let(:stamp) { Time.new(2026, 10, 18, 12, 0, 0) }
    let(:base) { File.join(BACKUP_DIR, 'L5-snapshot-2026-10-18-12-00-00') }

    before do
      install('5.22.0')
      allow(Gem).to receive(:win_platform?).and_return(true)
      allow(Time).to receive(:now).and_return(stamp)
    end

    # Makes File.rename raise +error+ for the first +times+ calls the block
    # matches (all of them when +times+ is nil) and returns the matching
    # calls as [from, to] pairs.
    def refuse_renames(times: nil, error: Errno::EACCES)
      matched = []
      allow(File).to receive(:rename).and_wrap_original do |original, from, to|
        if yield(from, to)
          matched << [from, to]
          raise error, to if times.nil? || matched.size <= times
        end
        original.call(from, to)
      end
      matched
    end

    it 'publishes the snapshot once the staging rename is allowed, waiting between attempts' do
      calls = refuse_renames(times: 2) { |from, to| to == base && from.include?('L5-staging-') }
      messages = capture_responses

      dir = manager.snapshot

      expect(dir).to eq(base)
      expect(calls.size).to eq(3)
      expect(File.read(File.join(dir, lich_name))).to eq("# lich 5.22.0\n")
      expect(File.read(File.join(dir, 'lib', 'version.rb'))).to eq("LICH_VERSION = '5.22.0'\n")
      expect(staging).to be_empty
      expect(manager).to have_received(:sleep).with(delays[0]).ordered
      expect(manager).to have_received(:sleep).with(delays[1]).ordered
      expect(manager).to have_received(:sleep).twice
      expect(messages.grep(/Snapshot failed/)).to be_empty
    end

    it 'says once per refused rename, before the first wait, that it is retrying' do
      refuse_renames(times: 2) { |from, to| to == base && from.include?('L5-staging-') }
      messages = capture_responses
      said_before_wait = []
      allow(manager).to receive(:sleep) { said_before_wait << messages.grep(/retrying/).size }

      manager.snapshot

      retry_lines = messages.grep(/retrying/)
      expect(retry_lines.size).to eq(1)
      expect(retry_lines.first).to include('L5-staging-')
      expect(retry_lines.first).to match(/up to 3 seconds/)
      expect(retry_lines.first).to match(/do not close/i)
      expect(said_before_wait).to eq([1, 1])
    end

    it 'says nothing about retrying when no rename is refused' do
      messages = capture_responses

      manager.snapshot

      expect(messages.grep(/retrying/)).to be_empty
    end

    [Errno::EPERM, Errno::EBUSY, Errno::EXDEV].each do |error|
      it "retries a staging rename refused with #{error.name.split('::').last}" do
        refuse_renames(times: 1, error: error) { |from, _to| from.include?('L5-staging-') }

        expect(manager.snapshot).to eq(base)
        expect(staging).to be_empty
      end
    end

    # Ruby on Windows raises EXDEV, not EACCES, when a directory rename to a
    # name that does not exist yet is refused with access denied, which is
    # what a scanner holding a freshly copied file inside it causes.
    context 'when Ruby reports the refused staging directory rename as EXDEV' do
      it 'waits it out like the other refusals and publishes the snapshot' do
        calls = refuse_renames(times: 2, error: Errno::EXDEV) { |from, to| to == base && from.include?('L5-staging-') }
        messages = capture_responses

        expect(manager.snapshot).to eq(base)

        expect(calls.size).to eq(3)
        expect(File.read(File.join(base, 'lib', 'version.rb'))).to eq("LICH_VERSION = '5.22.0'\n")
        expect(manager).to have_received(:sleep).twice
        expect(messages.grep(/retrying/).size).to eq(1)
        expect(messages.grep(/Snapshot failed/)).to be_empty
        expect(staging).to be_empty
      end

      it 'gives up after the last retry with the EXDEV, publishing nothing and removing the staging directory' do
        calls = refuse_renames(error: Errno::EXDEV) { |from, to| to == base && from.include?('L5-staging-') }
        messages = capture_responses

        expect { manager.snapshot }.to raise_error(Errno::EXDEV)

        expect(calls.size).to eq(delays.size + 1)
        expect(published).to be_empty
        expect(staging).to be_empty
        expect(messages).to include('No snapshot was saved and nothing was changed.')
      end

      it 'does not try another snapshot name, since nothing took this one' do
        calls = refuse_renames(error: Errno::EXDEV) { |from, _to| from.include?('L5-staging-') }

        expect { manager.snapshot }.to raise_error(Errno::EXDEV)

        expect(calls.map(&:last).uniq).to eq([base])
      end

      it 'does not retry it on other platforms, where EXDEV is a real cross-device rename' do
        allow(Gem).to receive(:win_platform?).and_return(false)
        calls = refuse_renames(times: 1, error: Errno::EXDEV) { |from, _to| from.include?('L5-staging-') }

        expect { manager.snapshot }.to raise_error(Errno::EXDEV)

        expect(calls.size).to eq(1)
        expect(manager).not_to have_received(:sleep)
      end
    end

    it 'gives up after the last retry, publishes nothing and removes the staging directory' do
      calls = refuse_renames { |from, to| to == base && from.include?('L5-staging-') }
      messages = capture_responses

      expect { manager.snapshot }.to raise_error(Errno::EACCES)

      expect(calls.size).to eq(delays.size + 1)
      delays.each { |delay| expect(manager).to have_received(:sleep).with(delay).ordered }
      expect(manager).to have_received(:sleep).exactly(delays.size).times
      expect(published).to be_empty
      expect(staging).to be_empty
      expect(messages).to include('No snapshot was saved and nothing was changed.')
    end

    it 'does not wait when the name was taken; it moves on to the next name' do
      refuse_renames do |_from, to|
        next false unless to == base

        FileUtils.mkdir_p(File.join(base, 'lib'))
        true
      end

      messages = capture_responses

      expect(manager.snapshot).to eq("#{base}-01")
      expect(manager).not_to have_received(:sleep)
      expect(staging).to be_empty
      expect(messages.grep(/retrying/)).to be_empty
    end

    it 'does not retry errors other than the transient ones' do
      calls = refuse_renames(error: Errno::ENOENT) { |from, _to| from.include?('L5-staging-') }

      expect { manager.snapshot }.to raise_error(Errno::ENOENT)

      expect(calls.size).to eq(1)
      expect(manager).not_to have_received(:sleep)
    end

    it 'does not retry on other platforms, where the refusal does not clear on its own' do
      allow(Gem).to receive(:win_platform?).and_return(false)
      calls = refuse_renames(times: 1) { |from, _to| from.include?('L5-staging-') }
      messages = capture_responses

      expect { manager.snapshot }.to raise_error(Errno::EACCES)

      expect(calls.size).to eq(1)
      expect(manager).not_to have_received(:sleep)
      expect(published).to be_empty
      expect(messages.grep(/retrying/)).to be_empty
    end

    context 'during a revert' do
      let(:live_lich) { File.join(LICH_DIR, lich_name) }
      let(:live_version) { File.join(LIB_DIR, 'version.rb') }

      before { make_snapshot('2026-10-01-00-00-00', '5.21.0') }

      it 'completes the swap when one rename is refused at first' do
        calls = refuse_renames(times: 1) { |from, to| to == live_lich && from.include?('.lich5-revert-new-') }
        messages = capture_responses

        manager.revert

        expect(calls.size).to eq(2)
        expect(tree(LIB_DIR)).to eq(tree(File.join(BACKUP_DIR, 'L5-snapshot-2026-10-01-00-00-00', 'lib')))
        expect(File.read(live_lich)).to eq("# lich 5.21.0\n")
        expect(File.read(File.join(SCRIPT_DIR, 'go2.lic'))).to eq("# go2 5.21.0\n")
        expect(revert_temp_dirs).to be_empty
        expect(messages).to include('Lich5 has been reverted to Lich5 version 5.21.0')
        expect(messages.grep(/retrying/).size).to eq(1)
      end

      it 'completes the swap when moving a live lib directory out is refused at first with EXDEV' do
        live_common = File.join(LIB_DIR, 'common')
        calls = refuse_renames(times: 1, error: Errno::EXDEV) { |from, to| from == live_common && to.include?('.lich5-revert-old-') }
        messages = capture_responses

        manager.revert

        expect(calls.size).to eq(2)
        expect(tree(LIB_DIR)).to eq(tree(File.join(BACKUP_DIR, 'L5-snapshot-2026-10-01-00-00-00', 'lib')))
        expect(revert_temp_dirs).to be_empty
        expect(messages).to include('Lich5 has been reverted to Lich5 version 5.21.0')
      end

      it 'warns, while the launcher is moved out, not to close Lich during the wait' do
        refuse_renames(times: 1) { |from, to| to == live_lich && from.include?('.lich5-revert-new-') }
        messages = capture_responses
        during_wait = []
        allow(manager).to receive(:sleep) do
          during_wait << [File.exist?(live_lich), messages.grep(/retrying/).last]
        end

        manager.revert

        expect(during_wait.size).to eq(1)
        launcher_present, warning = during_wait.first
        expect(launcher_present).to be(false)
        expect(warning).to include('.lich5-revert-new-')
        expect(warning).to match(/do not close/i)
      end

      it 'retries the undo too, so a briefly refused undo still restores everything' do
        before = live_state
        swap_calls = []
        undo_calls = []
        allow(File).to receive(:rename).and_wrap_original do |original, from, to|
          if to == live_lich && from.include?('.lich5-revert-new-')
            swap_calls << [from, to]
            raise Errno::EACCES, to
          end
          if to == live_version && from.include?('.lich5-revert-old-')
            undo_calls << [from, to]
            raise Errno::EACCES, to if undo_calls.size == 1
          end
          original.call(from, to)
        end
        messages = capture_responses

        expect { manager.revert }.to raise_error(Errno::EACCES)

        expect(swap_calls.size).to eq(delays.size + 1)
        expect(undo_calls.size).to eq(2)
        expect(live_state).to eq(before)
        expect(revert_temp_dirs).to be_empty
        expect(messages).to include('Every change was undone; your installation is as it was.')
      end

      # The one rename in a revert whose target can exist: an undo that
      # moves a file back over a name an earlier undo already failed to
      # clear. The run is kept by then, so waiting could not change that.
      it 'does not wait on an undo whose target an earlier failed undo left in place, and loses nothing' do
        old_back = []
        allow(File).to receive(:rename).and_wrap_original do |original, from, to|
          raise Errno::EACCES, to if to == live_lich && from.include?('.lich5-revert-new-')
          raise Errno::EACCES, to if from == live_version && to.include?('.lich5-revert-new-')

          if to == live_version && from.include?('.lich5-revert-old-')
            old_back << [from, to]
            raise Errno::EACCES, to
          end
          original.call(from, to)
        end
        messages = capture_responses

        expect { manager.revert }.to raise_error(Errno::EACCES)

        expect(old_back.size).to eq(1)
        expect(messages.grep(/retrying/).grep(/lich5-revert-old-/)).to be_empty
        expect(File.read(live_version)).to eq("LICH_VERSION = '5.21.0'\n")
        old_lib = revert_temp_dirs.find { |path| path.start_with?(LIB_DIR) && path.include?('-old-') }
        expect(File.read(File.join(old_lib, 'version.rb'))).to eq("LICH_VERSION = '5.22.0'\n")
        expect(messages).to include('Some changes could not be undone. Your previous files are kept in:')
        expect(messages).to include("    #{old_lib}")
      end
    end
  end
end
