# frozen_string_literal: true

require 'timeout'
require_relative '../../../spec_helper'
require_relative '../../../../lib/common/limitedarray'
require_relative '../../../../lib/common/feature_flags'
require_relative '../../../../lib/common/downstreamhook'
require_relative '../../../../lib/common/upstreamhook'
require_relative '../../../../lib/dragonrealms/commons/common'

# DRC.unpause_all and DRC.unpause_all_list must undo only the pauses
# DRC.pause_all and DRC.smart_pause_all made (issue #2786). They used to
# resume every matching script that was paused at restore time, so a pause
# the user (or another script) made during the operation was undone.
#
# Everything here runs the real Lich::Common::Script pause code and the real
# DRC helpers; only the calling script's identity and the output sinks are
# stubbed.
RSpec.describe 'Pause ownership: DRC.pause_all/unpause_all and DRC.smart_pause_all/unpause_all_list' do
  let(:script_class) { Lich::Common::Script }
  let(:subscript_class) { Lich::Common::SubScript }
  let(:drc) { Lich::DragonRealms::DRC }
  let(:coordinator) { build_script('pattern-hues') }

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
    allow_any_instance_of(script_class).to receive(:respond) { |script, message| responses << [script.name, message] }
    # The calling script is per thread, as it is for real scripts, so two
    # threads can call the helpers as two different scripts.
    allow(script_class).to receive(:current) { Thread.current[:pause_spec_caller] }
    allow(script_class).to receive(:current_without_pause) { Thread.current[:pause_spec_caller] }
    # DRC names the top-level Script, which spec_helper stands in for;
    # point it at the real class for these examples.
    stub_const('Script', script_class)
    allow(drc).to receive(:pause) # pause_all's `pause 1`
    call_as(coordinator)
    Lich::Messaging.clear_messages!
  end

  after do
    $pause_all_lock.unlock if $pause_all_lock.owned?
    Thread.current[:pause_spec_caller] = nil
    %i[@pause_all_tokens @pause_all_no_unpause].each do |ivar|
      drc.remove_instance_variable(ivar) if drc.instance_variable_defined?(ivar)
    end
    script_class.list.each { |script| script.kill(context: :shutdown) if script.running? }
    script_class.class_variable_set(:@@running, [])
    script_class.class_variable_set(:@@stopping, [])
  end

  def build_script(name, paused: false, no_pause_all: false)
    script_class.allocate.tap do |script|
      script.instance_variable_set(:@name, name)
      script.instance_variable_set(:@custom, false)
      script.instance_variable_set(:@quiet, true)
      script.instance_variable_set(:@thread_group, ThreadGroup.new)
      script.instance_variable_set(:@die_with, [])
      script.instance_variable_set(:@paused, paused)
      script.instance_variable_set(:@at_exit_procs, [])
      script.instance_variable_set(:@watchfor, {})
      script.instance_variable_set(:@downstream_buffer, [])
      script.instance_variable_set(:@upstream_buffer, [])
      script.instance_variable_set(:@match_stack_labels, [])
      script.instance_variable_set(:@match_stack_strings, [])
      script.instance_variable_set(:@killer_mutex, Mutex.new)
      script.instance_variable_set(:@killed_externally, false)
      script.instance_variable_set(:@kill_source, nil)
      script.instance_variable_set(:@kill_requested, false)
      script.instance_variable_set(:@cleanup_started, false)
      script.instance_variable_set(:@completed_successfully, false)
      script.instance_variable_set(:@hidden, false)
      script.instance_variable_set(:@no_kill_all, false)
      script.instance_variable_set(:@no_pause_all, no_pause_all)
      script.instance_variable_set(:@ignore_pause, false)
    end
  end

  # Registers each script as running, then links each child to its parent.
  #
  # @param links [Hash{Script => Script}] child => parent
  def run_family(*scripts, links: {})
    script_class.class_variable_set(:@@running, scripts)
    links.each { |child, parent| expect(parent.register_child(child)).to equal(child) }
  end

  # Adds +script+ to the running list, as a script started mid-operation.
  def start_running(script)
    script_class.class_variable_set(:@@running, script_class.class_variable_get(:@@running) + [script])
  end

  # Takes +script+ off the running list, as a script that exited.
  def stop_running(script)
    script_class.class_variable_set(:@@running, script_class.class_variable_get(:@@running).reject { |s| s.equal?(script) })
  end

  # @return [Array<Array(String, String)>] [script name, message] per respond
  def responses
    @responses ||= []
  end

  # @return [Array<String>] the DRC messages logged so far
  def drc_messages
    Lich::Messaging.messages.map { |m| m[:message] }
  end

  # Makes +script+ the calling script on this thread.
  def call_as(script)
    Thread.current[:pause_spec_caller] = script
  end

  # Starts a real subscript of +parent+, detached from it so a parent's pause
  # does not reach it, and adds it to the running list.
  #
  # @return [Array(Script, Queue)] the subscript and the queue that ends it
  def start_real_subscript(parent)
    finished = Queue.new
    sub = subscript_class.start(parent: parent) { finished.pop }
    expect(parent.unregister_child(sub)).to be_truthy
    start_running(sub)
    [sub, finished]
  end

  def not_paused
    satisfy('not paused') { |script| !script.paused? }
  end

  describe 'DRC.pause_all / DRC.unpause_all' do
    it 'resumes what it paused and leaves pre-paused, no_pause_all and calling scripts alone' do
      peer = build_script('peer')
      already = build_script('already', paused: true)
      exempt = build_script('exempt', no_pause_all: true)
      run_family(coordinator, peer, already, exempt)

      expect(drc.pause_all).to be(true)
      expect(peer).to be_paused
      expect([coordinator, exempt]).to all(not_paused)

      expect(drc.unpause_all).to be(true)
      expect(peer).not_to be_paused
      expect(already).to be_paused
      expect([coordinator, exempt]).to all(not_paused)
      expect($pause_all_lock).not_to be_locked
    end

    # Issue #2786, first sequence.
    it "keeps the user's pause when the user unpaused and paused a script during the operation" do
      peer = build_script('peer')
      run_family(coordinator, peer)
      drc.pause_all

      peer.unpause # ;u peer
      peer.pause   # ;p peer
      drc.unpause_all

      expect(peer).to be_paused
      expect($pause_all_lock).not_to be_locked
    end

    # Issue #2786, second sequence.
    it 'leaves paused a script started during the operation and then paused' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      drc.pause_all

      newcomer = build_script('newcomer')
      start_running(newcomer)
      newcomer.pause
      drc.unpause_all

      expect(newcomer).to be_paused
      expect(peer).not_to be_paused
    end

    # Found by the maintainer while validating #2786: pause_all skipped the
    # no_pause_all script, but unpause_all still resumed the user's pause.
    it 'leaves paused a no_pause_all script the user paused during the operation' do
      exempt = build_script('exempt', no_pause_all: true)
      run_family(coordinator, exempt)
      drc.pause_all
      expect(exempt).not_to be_paused

      exempt.pause
      drc.unpause_all

      expect(exempt).to be_paused
    end

    it 'restores a parent and the children it held, and keeps a child paused again on its own' do
      parent = build_script('parent')
      held = build_script('held')
      repaused = build_script('repaused')
      run_family(coordinator, parent, held, repaused, links: { held => parent, repaused => parent })
      drc.pause_all
      expect([parent, held, repaused]).to all(be_paused)

      repaused.unpause
      repaused.pause
      drc.unpause_all

      expect([parent, held]).to all(not_paused)
      expect(repaused).to be_paused
    end

    it 'restores a child that comes before its parent in the running list' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(coordinator, child, parent, links: { child => parent })
      drc.pause_all

      drc.unpause_all

      expect([parent, child]).to all(not_paused)
    end

    it 'skips a script that exited during the operation and resumes the rest' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      exiting, = start_real_subscript(peer)
      drc.pause_all
      expect(exiting).to be_paused

      exiting.kill
      expect(exiting.join(2)).to equal(exiting)
      responses.clear
      expect(drc.unpause_all).to be(true)

      expect(peer).not_to be_paused
      expect(responses.map(&:first)).not_to include(exiting.name) # not even "is not paused"
      expect($pause_all_lock).not_to be_locked
    end

    it 'does not reach back into an earlier cycle' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      drc.pause_all
      drc.unpause_all
      peer.pause # the user's pause, after that operation finished

      drc.pause_all
      drc.unpause_all

      expect(peer).to be_paused
      expect(drc.instance_variable_get(:@pause_all_tokens)).to be_nil
    end

    it 'returns false from pause_all, pausing nothing, while another caller holds the lock' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      $pause_all_lock.lock

      expect(drc.pause_all).to be(false)
      expect(peer).not_to be_paused
    end

    it 'lets only one of two callers racing on other threads take the lock and pause' do
      callers = [build_script('caller-a', no_pause_all: true), build_script('caller-b', no_pause_all: true)]
      peer = build_script('peer')
      run_family(*callers, peer)

      10.times do
        gate = Queue.new
        tried = Queue.new
        finish = Queue.new
        threads = callers.map do |caller_script|
          Thread.new do
            call_as(caller_script)
            gate.pop(timeout: 5)
            took = drc.pause_all
            tried << took
            finish.pop(timeout: 5) # hold the lock until both have tried
            drc.unpause_all if took
            took
          end
        end
        callers.size.times { gate << true }
        results = Array.new(callers.size) { tried.pop(timeout: 5) }
        expect(peer).to be_paused
        callers.size.times { finish << true }
        # The queue holds the results in the order the callers finished
        # trying, which need not be the order the threads were made in.
        expect(threads.map { |thread| thread.join(5)&.value }).to match_array(results)

        expect(results.count(true)).to eq(1)
        expect(results.count(false)).to eq(1)
        expect(peer).not_to be_paused
        expect($pause_all_lock).not_to be_locked
      end
    end

    it 'returns false from unpause_all, doing nothing, on a thread that does not hold the lock' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      drc.pause_all

      other = Thread.new { drc.unpause_all }
      expect(other.join(2)).to be_truthy
      expect(other.value).to be(false)
      expect(peer).to be_paused
      expect($pause_all_lock).to be_owned

      expect(drc.unpause_all).to be(true)
      expect(peer).not_to be_paused
    end
  end

  describe 'DRC::PausedScriptList' do
    let(:list_class) { Lich::DragonRealms::DRC::PausedScriptList }

    it 'hands back a list it is given, and wraps a plain array or nil in one that carries no pauses' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      list = drc.smart_pause_all

      expect(list_class.coerce(list)).to equal(list)
      expect(list.pauses.map(&:first)).to eq([peer])
      plain = list_class.coerce(%w[peer other])
      expect(plain).to eq(%w[peer other])
      expect(plain.pauses).to be_empty
      expect(plain.unclaimed_names).to eq(%w[peer other])
      expect(list_class.coerce(nil)).to eq([])
    end

    it 'loses its pauses in a map, select, to_a or + copy, and keeps them in a dup' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      list = drc.smart_pause_all

      [list.map(&:itself), list.select { true }, list.to_a, list + []].each do |copy|
        expect(copy).to eq(['peer'])
        expect(copy).not_to be_a(list_class)
      end
      expect(list.dup.pauses).to eq(list.pauses)
    end
  end

  describe 'DRC.smart_pause_all / DRC.unpause_all_list' do
    it 'returns the names of the scripts it paused, usable as the plain array it used to be' do
      peer = build_script('peer')
      already = build_script('already', paused: true)
      exempt = build_script('exempt', no_pause_all: true)
      run_family(coordinator, peer, already, exempt)

      list = drc.smart_pause_all

      expect(list).to eq(['peer'])
      expect(['peer']).to eq(list)
      expect(list).to be_a(Array)
      expect(list).to include('peer')
      expect(list.join(',')).to eq('peer')
      expect(list.to_s).to eq('["peer"]')
      expect(list.to_a).to eq(['peer'])
      expect(drc_messages).to include('DRC: Pausing ["peer"] to run pattern-hues')
      expect(coordinator).not_to be_paused
    end

    it 'resumes a script still in the pause it made' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      list = drc.smart_pause_all

      drc.unpause_all_list(list)

      expect(peer).not_to be_paused
      expect(drc_messages).to include('DRC: Unpausing ["peer"], pattern-hues has finished.')
    end

    # Issue #2786, third sequence.
    it "keeps the user's pause when the user unpaused and paused a script during the operation" do
      peer = build_script('peer')
      run_family(coordinator, peer)
      list = drc.smart_pause_all

      peer.unpause # ;u peer
      peer.pause   # ;p peer
      drc.unpause_all_list(list)

      expect(peer).to be_paused
      expect(drc_messages).to include('DRC: Leaving ["peer"] paused; their pause is not the one pattern-hues made.')
      expect(drc_messages.grep(/Unpausing/)).to be_empty
    end

    # Issue #2786, fourth sequence.
    # The exit goes through Script#kill, so Lich's exit cleanup clears the old
    # script's pause and drops it from Script.running, as it does in play.
    it 'leaves paused, with no note, a script that exited and started again under the same name, then was paused' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      list = drc.smart_pause_all

      expect(peer.kill_sync(timeout: 2)).to be_truthy
      expect(peer).not_to be_paused
      expect(script_class.running).not_to include(peer)
      restarted = build_script('peer')
      start_running(restarted)
      restarted.pause
      Lich::Messaging.clear_messages!
      drc.unpause_all_list(list)

      expect(restarted).to be_paused
      expect(drc_messages).to eq(['DRC: pattern-hues has finished.'])
    end

    # Found by the maintainer while validating #2786: no action is needed
    # during the operation, matching by name resumed both copies.
    it 'resumes only the copy it paused when two scripts share a name and one was already paused' do
      user_paused = build_script('peer', paused: true)
      running = build_script('peer')
      run_family(coordinator, user_paused, running)
      list = drc.smart_pause_all
      expect(list).to eq(['peer'])

      drc.unpause_all_list(list)

      expect(running).not_to be_paused
      expect(user_paused).to be_paused
    end

    # Two smart_pause_all callers can overlap (it takes no lock), so each
    # list has to carry its own pauses: one held in module state would be
    # overwritten by the second caller.
    it "keeps a second caller's pause when the first caller finishes" do
      first = coordinator.tap { |s| s.no_pause_all = true } # each caller leaves the other running
      second = build_script('second-caller', no_pause_all: true)
      peer = build_script('peer')
      run_family(first, second, peer)
      first_list = drc.smart_pause_all
      peer.unpause # ;u peer

      call_as(second)
      second_list = drc.smart_pause_all
      expect(second_list).to eq(['peer'])
      call_as(first)
      drc.unpause_all_list(first_list)
      expect(peer).to be_paused

      call_as(second)
      drc.unpause_all_list(second_list)
      expect(peer).not_to be_paused
    end

    it 'resumes the first caller\'s scripts when a second caller pauses others in between' do
      first = coordinator.tap { |s| s.no_pause_all = true } # each caller leaves the other running
      second = build_script('second-caller', no_pause_all: true)
      early = build_script('early')
      run_family(first, second, early)
      first_list = drc.smart_pause_all
      late = build_script('late')
      start_running(late)

      call_as(second)
      second_list = drc.smart_pause_all
      expect(second_list).to eq(['late'])
      call_as(first)
      drc.unpause_all_list(first_list)

      expect(early).not_to be_paused
      expect(late).to be_paused
      call_as(second)
      drc.unpause_all_list(second_list)
      expect(late).not_to be_paused
    end

    it 'gives two callers racing on other threads only the scripts each paused, and releases each set alone' do
      callers = [build_script('caller-a', no_pause_all: true), build_script('caller-b', no_pause_all: true)]
      peers = Array.new(24) { |i| build_script("peer-#{i}") }
      run_family(*callers, *peers)
      # Widen the gap between seeing a script unpaused and pausing it, so a
      # check-then-pause that is not one atomic step loses this race.
      peers.each do |peer|
        allow(peer).to(receive(:paused?).and_wrap_original { |original| original.call.tap { sleep 0.001 } })
      end

      20.times do
        gate = Queue.new
        threads = callers.map do |caller_script|
          Thread.new do
            call_as(caller_script)
            gate.pop(timeout: 5)
            drc.smart_pause_all
          end
        end
        callers.size.times { gate << true }
        lists = threads.map { |thread| thread.join(5)&.value }
        expect(lists).to all(be_a(Array))

        first_list, second_list = lists
        expect((first_list + second_list).sort).to eq(peers.map(&:name).sort)
        first_peers, second_peers = peers.partition { |peer| first_list.include?(peer.name) }

        call_as(callers[0])
        drc.unpause_all_list(first_list)
        expect(first_peers).to all(not_paused)
        expect(second_peers).to all(be_paused)

        call_as(callers[1])
        drc.unpause_all_list(second_list)
        expect(peers).to all(not_paused)
      end
    end

    it 'restores a parent and the children it held, and keeps a child paused again on its own' do
      parent = build_script('parent')
      held = build_script('held')
      repaused = build_script('repaused')
      run_family(coordinator, parent, held, repaused, links: { held => parent, repaused => parent })
      list = drc.smart_pause_all
      expect(list).to eq(['parent'])

      repaused.unpause
      repaused.pause
      drc.unpause_all_list(list)

      expect([parent, held]).to all(not_paused)
      expect(repaused).to be_paused
    end

    it 'skips a script that exited during the operation and resumes the rest' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      exiting, = start_real_subscript(peer)
      list = drc.smart_pause_all
      expect(list).to include(exiting.name)

      exiting.kill
      expect(exiting.join(2)).to equal(exiting)
      stop_running(exiting)
      responses.clear
      drc.unpause_all_list(list)

      expect(peer).not_to be_paused
      expect(responses.map(&:first)).not_to include(exiting.name) # not even "is not paused"
    end

    it 'does not resume a script from a list kept from an earlier cycle' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      stale = drc.smart_pause_all
      drc.unpause_all_list(stale)
      peer.pause # the user's pause, after that operation finished

      drc.unpause_all_list(stale)

      expect(peer).to be_paused
    end

    it 'keeps its pauses through dup and clone' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      list = drc.smart_pause_all
      peer.unpause
      peer.pause

      drc.unpause_all_list(list.dup)
      drc.unpause_all_list(list.clone)

      expect(peer).to be_paused
    end

    it 'does not resume a script whose name was removed from the list in place' do
      kept = build_script('kept')
      resumed = build_script('resumed')
      run_family(coordinator, kept, resumed)
      list = drc.smart_pause_all

      list.delete('kept')
      drc.unpause_all_list(list)

      expect(kept).to be_paused
      expect(resumed).not_to be_paused
    end

    describe 'with a plain array of names (best effort)' do
      it 'resumes listed paused scripts by name and leaves unlisted and no_pause_all ones alone' do
        listed = build_script('listed', paused: true)
        unlisted = build_script('unlisted', paused: true)
        exempt = build_script('exempt', paused: true, no_pause_all: true)
        run_family(coordinator, listed, unlisted, exempt)

        drc.unpause_all_list(%w[listed exempt])

        expect(listed).not_to be_paused
        expect([unlisted, exempt]).to all(be_paused)
        expect(drc_messages).to include('DRC: Unpausing ["listed"], pattern-hues has finished.')
      end

      # A copy made with map or select is a plain Array, so it carries no
      # pauses: it can only match by name, and so cannot tell a re-pause from
      # the helper's own.
      it 'falls back to names for a map or select copy of the returned list' do
        mapped = build_script('mapped')
        selected = build_script('selected')
        run_family(coordinator, mapped, selected)
        list = drc.smart_pause_all
        [mapped, selected].each do |script|
          script.unpause
          script.pause
        end

        drc.unpause_all_list(list.map(&:itself).select { |name| name == 'mapped' })
        drc.unpause_all_list(list.select { |name| name == 'selected' })

        expect([mapped, selected]).to all(not_paused)
      end

      it 'resumes, by name, a name appended to the returned list' do
        peer = build_script('peer')
        appended = build_script('appended', paused: true)
        run_family(coordinator, peer, appended)
        list = drc.smart_pause_all
        list << 'appended'

        drc.unpause_all_list(list)

        expect([peer, appended]).to all(not_paused)
      end
    end

    it 'treats nil and an empty list as nothing to resume' do
      peer = build_script('peer', paused: true)
      run_family(coordinator, peer)

      drc.unpause_all_list(nil)
      drc.unpause_all_list([])
      drc.unpause_all_list(drc.smart_pause_all)

      expect(peer).to be_paused
      expect(drc_messages.grep(/Unpausing|Leaving/)).to be_empty
      expect(drc_messages.count('DRC: pattern-hues has finished.')).to eq(3)
    end
  end
end
