# frozen_string_literal: true

require_relative '../../../spec_helper'
require_relative '../../../../lib/common/limitedarray'
require_relative '../../../../lib/common/feature_flags'
require_relative '../../../../lib/common/downstreamhook'
require_relative '../../../../lib/common/upstreamhook'
require_relative '../../../../lib/dragonrealms/commons/common'

# A coordinator killed while it holds DRC.safe_pause_list's pauses must leave
# no script paused by it and resume no script someone else paused since
# (issue #2785). DRC.with_scripts_paused undoes the pauses in an ensure on the
# pausing thread, which still holds $safe_pause_lock while Thread#kill unwinds
# it, and holds off interrupts while the pauses are made and undone.
#
# Every example runs the real Lich::Common::Script and SubScript lifecycle
# and the real DRC helpers. The coordinator and its peers are real
# SubScripts on their own threads, and kills go through the real Script#kill,
# which kills the worker threads (Thread#kill) and runs before_dying on a
# cleanup thread. Only the output sinks are stubbed. Timing is forced with
# Queues: a hook parks the coordinator at a chosen point, the example kills it
# there, and every wait is bounded by a count cap and a deadline.
RSpec.describe 'DRC.with_scripts_paused when the coordinator is killed' do
  let(:script_class) { Lich::Common::Script }
  let(:subscript_class) { Lich::Common::SubScript }
  let(:drc) { Lich::DragonRealms::DRC }

  before(:context) do
    require_relative '../../../../lib/common/script'
  end

  after(:context) do
    %i[SubScript ExecScript WizardScript Script Scripting TRUSTED_SCRIPT_BINDING].each do |const_name|
      Lich::Common.send(:remove_const, const_name) if Lich::Common.const_defined?(const_name, false)
    end
    $LOADED_FEATURES.delete_if { |path| path.end_with?('/lib/common/script.rb') }
  end

  before do
    script_class.class_variable_set(:@@running, [])
    script_class.class_variable_set(:@@stopping, [])
    allow(Lich).to receive(:log)
    allow(Lich::Common::FeatureFlags).to receive(:enabled?).with(:script_kill_metrics).and_return(false)
    allow_any_instance_of(script_class).to receive(:report_errors) { |_script, &block| block.call }
    allow_any_instance_of(script_class).to receive(:respond) { |script, message| run_respond_hook(script, message) }
    # DRC names the top-level Script, which spec_helper stands in for.
    stub_const('Script', script_class)
    Lich::Messaging.clear_messages!
    reset_drc_pause_state
    @gates = []
    @busy = gate
    @respond_hooks = {}
  end

  after do
    # Free every parked thread first, so no kill below waits on one.
    @gates.each { |gate| 3.times { gate << :released } }
    script_class.list.each { |script| script.kill_sync(context: :shutdown, timeout: 2) if script.running? }
    expect($safe_pause_lock).not_to be_locked
    script_class.class_variable_set(:@@running, [])
    script_class.class_variable_set(:@@stopping, [])
    reset_drc_pause_state
  end

  # Clears the module state safe_pause_list keeps for the lock holder.
  def reset_drc_pause_state
    %i[@safe_pause_tokens @safe_pause_holder @safe_pause_prev_ignore_pause].each do |ivar|
      drc.instance_variable_set(ivar, nil)
    end
  end

  # @return [Queue] a queue a parked thread pops; released in teardown
  def gate
    Queue.new.tap { |queue| @gates << queue }
  end

  # A gate for a block that stays busy until the coordinator is killed.
  # Released in teardown too, so a regression that holds the kill off
  # (a thread under handle_interrupt never dies on its own) cannot hang the
  # process at exit.
  attr_reader :busy

  # Pops +queue+, failing the example instead of hanging.
  def take(queue, what = 'a signal')
    value = queue.pop(timeout: 5)
    raise "timed out waiting for #{what}" if value.nil?

    value
  end

  # Polls a condition that no queue can signal (a thread's state, the running
  # list), with a count cap and a deadline.
  def wait_for(what, cap: 5000, deadline: 5)
    limit = Process.clock_gettime(Process::CLOCK_MONOTONIC) + deadline
    cap.times do
      return true if yield
      raise "timed out waiting for #{what}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > limit

      sleep 0.001
    end
    raise "gave up waiting for #{what} after #{cap} checks"
  end

  def run_respond_hook(script, message)
    @respond_hooks.delete([script, message])&.call
  end

  # Parks the thread that announces +script+'s pause, at the announcement.
  #
  # @return [Queue] signalled when a thread is parked there
  def park_at_pause_notice(script, hold)
    reached = Queue.new
    @respond_hooks[[script, "--- Lich: #{script.name} paused."]] = lambda do
      reached << :parked
      hold.pop
    end
    reached
  end

  # Parks the caller of +method_name+ on +script+, after the real method has
  # run, when the caller is the worker recorded in +worker+.
  def park_after(script, method_name, hold, worker)
    reached = Queue.new
    allow(script).to receive(method_name).and_wrap_original do |original, *args|
      result = original.call(*args)
      if Thread.current.equal?(worker[:thread])
        reached << :parked
        hold.pop
      end
      result
    end
    reached
  end

  # A real script that idles until teardown.
  def idle_script(parent: nil)
    idle = gate
    subscript_class.start(parent: parent) { idle.pop }
  end

  # Starts a real script that runs +body+ on its worker thread. The worker
  # is recorded in +worker+ before +body+ runs, for hooks that must fire only
  # on it.
  #
  # @return [Array(SubScript, Thread)] the script and its worker
  def start_coordinator(worker = {}, &body)
    started = Queue.new
    script = subscript_class.start(parent: nil) do
      worker[:thread] = Thread.current
      started << Thread.current
      body.call
    end
    [script, take(started, 'the coordinator to start')]
  end

  # Kills +script+ through Script#kill and waits until the kill has reached
  # +worker+: pending (held off) or already acted on.
  def kill_and_wait_for_arrival(script, worker)
    script.kill
    wait_for('the kill to reach the worker') { worker.pending_interrupt? || !worker.alive? }
  end

  def wait_for_death(script, worker)
    wait_for('the worker to die') { !worker.alive? }
    wait_for('the cleanup to finish') { !script.running? }
  end

  def drc_messages
    Lich::Messaging.messages.map { |entry| entry[:message] }
  end

  # The common post-kill expectations: nothing the coordinator paused is
  # still in its pause, the lock is free and the holder state is gone.
  def expect_released(*scripts)
    scripts.each { |script| expect(script).not_to be_paused, "#{script.name} is still paused" }
    expect($safe_pause_lock).not_to be_locked
    expect(drc.instance_variable_get(:@safe_pause_tokens)).to be_nil
    expect(drc.instance_variable_get(:@safe_pause_holder)).to be_nil
  end

  describe 'without a kill' do
    it 'pauses the others for the block, yields their list, resumes them and returns true' do
      first = idle_script
      second = idle_script
      seen = Queue.new
      outcome = Queue.new
      coordinator, = start_coordinator do
        outcome << drc.with_scripts_paused { |list| seen << [list.dup, first.paused?, second.paused?] }
      end

      expect(take(seen)).to eq([[first, second], true, true])
      expect(take(outcome)).to be(true)
      expect_released(first, second)
      expect(drc_messages).to include("DRC: Pausing #{[first.name, second.name]} to run #{coordinator.name}")
    end

    it 'returns false without running the block while another caller holds the lock' do
      peer = idle_script
      holder_ready = Queue.new
      holder_release = gate
      start_coordinator do
        list = drc.safe_pause_list
        holder_ready << list
        holder_release.pop
        drc.safe_unpause_list(list)
      end
      expect(take(holder_ready)).to eq([peer])
      outcome = Queue.new
      ran = []
      start_coordinator { outcome << drc.with_scripts_paused { ran << :block } }

      expect(take(outcome)).to be(false)
      expect(ran).to be_empty
      expect(peer).to be_paused
    end

    it 'resumes the scripts and re-raises when the block raises' do
      peer = idle_script
      outcome = Queue.new
      start_coordinator do
        drc.with_scripts_paused { raise ArgumentError, 'tend failed' }
      rescue ArgumentError => e
        outcome << e.message
      end

      expect(take(outcome)).to eq('tend failed')
      expect_released(peer)
    end

    it 'returns false for a nested call and still resumes everything after the outer block' do
      peer = idle_script
      outcome = Queue.new
      start_coordinator do
        outer = drc.with_scripts_paused { outcome << drc.with_scripts_paused { outcome << :inner_ran } }
        outcome << outer
      end

      expect(take(outcome)).to be(false)
      expect(take(outcome)).to be(true)
      expect_released(peer)
    end

    it 'needs a block, and takes no lock without one' do
      expect { drc.with_scripts_paused }.to raise_error(ArgumentError, /needs a block/)
      expect($safe_pause_lock).not_to be_locked
    end

    # The block gets a copy: the ensure releases from its own list, so a block
    # that consumes or rewrites the one it was given cannot strand a pause.
    it 'resumes every script and keeps a user re-pause when the block shifts its list and returns' do
      taken = idle_script
      repaused = idle_script
      outcome = Queue.new
      coordinator, = start_coordinator do
        outcome << drc.with_scripts_paused do |list|
          list.shift
          repaused.unpause # ;u
          repaused.pause   # ;p
        end
      end

      expect(take(outcome)).to be(true)
      expect(repaused).to be_paused
      expect_released(taken)
      expect(drc_messages).to include(
        "DRC: Unpausing #{[taken.name]}, #{coordinator.name} has finished.",
        "DRC: Leaving #{[repaused.name]} paused; their pause is not the one #{coordinator.name} made."
      )
    end

    it 'resumes every script and restores the caller when the block rewrites its list in place' do
      first = idle_script
      second = idle_script
      outcome = Queue.new
      coordinator, = start_coordinator do
        outcome << drc.with_scripts_paused { |list| list.map!(&:name) }
      end

      expect(take(outcome)).to be(true)
      expect_released(first, second)
      expect(coordinator.ignore_pause).to be(false)
      seen = Queue.new
      start_coordinator { seen << drc.with_scripts_paused { seen << [first.paused?, second.paused?] } }
      expect(take(seen)).to eq([true, true])
      expect(take(seen)).to be(true)
      expect_released(first, second)
    end
  end

  describe 'killed after safe_pause_list returned (inside the block)' do
    it 'resumes every script it paused and frees the lock' do
      first = idle_script
      second = idle_script
      in_block = Queue.new
      block_hold = gate
      coordinator, worker = start_coordinator do
        drc.with_scripts_paused do |list|
          in_block << list
          block_hold.pop
        end
      end
      expect(take(in_block)).to eq([first, second])

      coordinator.kill
      wait_for_death(coordinator, worker)

      expect_released(first, second)
    end

    it 'resumes every script it paused when the block took one off its list first' do
      taken = idle_script
      left = idle_script
      in_block = Queue.new
      block_hold = gate
      coordinator, worker = start_coordinator do
        drc.with_scripts_paused do |list|
          in_block << list.shift
          block_hold.pop
        end
      end
      expect(take(in_block)).to equal(taken)

      coordinator.kill
      wait_for_death(coordinator, worker)

      expect_released(taken, left)
      seen = Queue.new
      start_coordinator { seen << drc.with_scripts_paused { seen << [taken.paused?, left.paused?] } }
      expect(take(seen)).to eq([true, true])
      expect(take(seen)).to be(true)
      expect_released(taken, left)
    end

    it "keeps a pause the user made again during the block, and resumes the rest (#2785's closing case)" do
      repaused = idle_script
      other = idle_script
      in_block = Queue.new
      block_hold = gate
      coordinator, worker = start_coordinator do
        drc.with_scripts_paused do |list|
          in_block << list
          block_hold.pop
        end
      end
      take(in_block)
      repaused.unpause
      repaused.pause

      coordinator.kill
      wait_for_death(coordinator, worker)

      expect(repaused).to be_paused
      expect_released(other)
      expect(drc_messages).to include(
        "DRC: Leaving #{[repaused.name]} paused; their pause is not the one #{coordinator.name} made."
      )
    end
  end

  describe 'killed before safe_pause_list returned' do
    it "keeps a pause the user made again after the first pause, and resumes the rest (#2785's closing case)" do
      first = idle_script
      second = idle_script
      hold = gate
      reached = park_at_pause_notice(second, hold)
      coordinator, worker = start_coordinator { drc.with_scripts_paused { busy.pop } }
      take(reached, 'the second pause')
      expect(first).to be_paused
      first.unpause
      first.pause

      kill_and_wait_for_arrival(coordinator, worker)
      hold << :go
      wait_for_death(coordinator, worker)

      expect(first).to be_paused
      expect_released(second)
    end

    # Each point is a place where a kill used to leave a script paused for
    # good: before a pause takes effect, between two pauses, during a
    # parent's cascade to its child, after Script#acquire_pause made a pause
    # but before its token reached the list, and after the last pause but
    # before the list was returned. +parent+ has a child, which its pause
    # cascades to.
    {
      'before the first pause takes effect'                        => %i[notice first],
      'between the first pause and the second'                     => %i[notice parent],
      'in the child cascade, with the parent paused and no token'  => %i[notice child],
      'after acquire_pause made the pause, before it was recorded' => %i[after_acquire first],
      'after the last pause, before the list was returned'         => %i[after_acquire parent]
    }.each do |point, (park, target)|
      it "resumes every script when the kill lands #{point}" do
        scripts = { first: idle_script, parent: idle_script }
        scripts[:child] = idle_script(parent: scripts[:parent])
        hold = gate
        box = {}
        reached =
          if park == :notice
            park_at_pause_notice(scripts[target], hold)
          else
            park_after(scripts[target], :acquire_pause, hold, box)
          end
        coordinator, worker = start_coordinator(box) { drc.with_scripts_paused { busy.pop } }
        take(reached, "the coordinator to park #{point}")

        kill_and_wait_for_arrival(coordinator, worker)
        hold << :go
        wait_for_death(coordinator, worker)

        expect_released(*scripts.values)
      end
    end
  end

  describe 'killed after Lich dropped the coordinator from Script.running' do
    # Lich's cleanup thread drops a killed script from Script.running while
    # the killed thread may still be unwinding, so Script.self is nil there.
    it 'finishes safe_pause_list and resumes everything when the kill was held off until then' do
      first = idle_script
      last = idle_script
      hold = gate
      box = {}
      reached = park_after(last, :acquire_pause, hold, box)
      coordinator, worker = start_coordinator(box) { drc.with_scripts_paused { busy.pop } }
      take(reached, 'the last pause')

      kill_and_wait_for_arrival(coordinator, worker)
      wait_for('Lich to drop the coordinator') { !script_class.running.include?(coordinator) }
      hold << :go
      wait_for_death(coordinator, worker)

      expect_released(first, last)
    end

    # Script.self can turn nil between safe_pause_list resolving the caller
    # and choosing whom to pause. The choice must use the caller resolved
    # before the lock, or a running script that shares the caller's name
    # gets paused as though the caller had no name.
    it 'chooses whom to pause by the caller resolved before the lock, after Script.self turns nil' do
      peer = idle_script
      namesake = idle_script
      caller_script = Struct.new(:name, :ignore_pause).new(namesake.name, false)
      allow(script_class).to receive(:self).and_return(caller_script, nil)

      begin
        list = drc.safe_pause_list
        expect(list).to eq([peer])
        expect(namesake).not_to be_paused
        expect(drc_messages).to include("DRC: Pausing #{[peer.name]} to run #{namesake.name}")

        drc.safe_unpause_list(list)
      ensure
        # This example holds the lock on the spec thread itself; free it on a
        # failure so the teardown check does not fail every later example.
        $safe_pause_lock.unlock if $safe_pause_lock.owned?
      end
      expect_released(peer)
      expect(drc_messages).to include("DRC: Unpausing #{[peer.name]}, #{namesake.name} has finished.")
    end

    it "completes safe_unpause_list, naming the coordinator, from the killed thread's ensure" do
      repaused = idle_script
      other = idle_script
      in_block = Queue.new
      block_hold = gate
      hold = gate
      coordinator, worker = start_coordinator do
        drc.with_scripts_paused do |list|
          in_block << list
          block_hold.pop
        end
      end
      take(in_block)
      repaused.unpause
      repaused.pause
      reached = park_after(other, :release_pause, hold, { thread: worker })

      coordinator.kill
      take(reached, 'the release')
      wait_for('Lich to drop the coordinator') { !script_class.running.include?(coordinator) }
      hold << :go
      wait_for_death(coordinator, worker)

      expect(repaused).to be_paused
      expect_released(other)
      expect(drc_messages).to include(
        "DRC: Unpausing #{[other.name]}, #{coordinator.name} has finished.",
        "DRC: Leaving #{[repaused.name]} paused; their pause is not the one #{coordinator.name} made."
      )
    end
  end

  describe 'a second coordinator waiting for the lock' do
    # The race that rules out undoing the pauses from before_dying: Ruby frees
    # the lock when the killed thread dies, a second coordinator takes it and
    # leaves the still-paused script off its list, and the late undo then
    # resumes that script in the middle of the second coordinator's operation.
    it "cannot take the lock until the killed coordinator's undo is complete, and is not undone by it" do
      first = idle_script
      second = idle_script
      in_block = Queue.new
      block_hold = gate
      a, a_worker = start_coordinator do
        drc.with_scripts_paused do |list|
          in_block << list
          block_hold.pop
        end
      end
      take(in_block)
      release_hold = gate
      reached = park_after(first, :release_pause, release_hold, { thread: a_worker })

      commands = Queue.new
      results = Queue.new
      b_hold = gate
      b, = start_coordinator do
        while commands.pop == :try
          outcome = drc.with_scripts_paused do |list|
            results << [:ran, list.dup, first.paused?, second.paused?]
            b_hold.pop
          end
          results << [:returned, outcome]
        end
      end

      a.kill
      take(reached, "A's undo")
      commands << :try
      expect(take(results)).to eq([:returned, false])

      release_hold << :go
      wait_for_death(a, a_worker)
      expect_released(first, second)

      commands << :try
      expect(take(results)).to eq([:ran, [first, second], true, true])
      expect(first).to be_paused
      expect(second).to be_paused
      b_hold << :go
      expect(take(results)).to eq([:returned, true])
      expect_released(first, second)
      commands << :stop
      wait_for('B to finish') { !b.running? }
    end
  end

  describe 'interrupted again while undoing' do
    it 'finishes resuming every script when Thread#raise reaches the killed thread mid-undo' do
      first = idle_script
      second = idle_script
      in_block = Queue.new
      block_hold = gate
      hold = gate
      coordinator, worker = start_coordinator do
        drc.with_scripts_paused do |list|
          in_block << list
          block_hold.pop
        end
      end
      take(in_block)
      reached = park_after(first, :release_pause, hold, { thread: worker })

      coordinator.kill
      take(reached, 'the first release')
      worker.raise(RuntimeError, 'second interrupt')
      hold << :go
      wait_for_death(coordinator, worker)

      expect_released(first, second)
    end
  end
end
