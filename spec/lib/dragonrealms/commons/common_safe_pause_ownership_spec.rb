# frozen_string_literal: true

require 'timeout'
require_relative '../../../spec_helper'
require_relative '../../../../lib/common/limitedarray'
require_relative '../../../../lib/common/feature_flags'
require_relative '../../../../lib/common/downstreamhook'
require_relative '../../../../lib/common/upstreamhook'
require_relative '../../../../lib/dragonrealms/commons/common'

# DRC.safe_unpause_list must undo only the pauses DRC.safe_pause_list made
# (issue #2655). It used to resume every listed script that was paused at
# restore time, so a user's `;unpause peer` then `;pause peer` during the
# protected operation was undone. Script#acquire_pause hands back a token
# for the pause it makes, and Script#release_pause resumes the script only
# while that pause is still the one in effect.
#
# Everything here runs the real Lich::Common::Script pause code and the real
# DRC helpers; only the calling script's identity and the output sinks are
# stubbed.
RSpec.describe 'Pause ownership: Script#acquire_pause/#release_pause and DRC.safe_pause_list' do
  let(:script_class) { Lich::Common::Script }
  let(:subscript_class) { Lich::Common::SubScript }
  let(:drc) { Lich::DragonRealms::DRC }
  let(:coordinator) { build_script('tendme') }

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
    allow(script_class).to receive(:current_without_pause).and_return(nil)
    Lich::Messaging.clear_messages!
  end

  after do
    $safe_pause_lock.unlock if $safe_pause_lock.owned?
    script_class.list.each { |script| script.kill(context: :shutdown) if script.running? }
    script_class.class_variable_set(:@@running, [])
    script_class.class_variable_set(:@@stopping, [])
  end

  def build_script(name, paused: false)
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
      script.instance_variable_set(:@no_pause_all, false)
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

  # @return [Array<Array(String, String)>] [script name, message] per respond
  def responses
    @responses ||= []
  end

  # @return [Array<String>] the DRC messages logged so far
  def drc_messages
    Lich::Messaging.messages.map { |m| m[:message] }
  end

  # Makes +script+ the calling script, as it is when a real script calls
  # DRC.safe_pause_list from its own thread.
  def call_as(script)
    allow(script_class).to receive(:current).and_return(script)
    allow(script_class).to receive(:current_without_pause).and_return(script)
  end

  describe 'Script#acquire_pause' do
    it 'pauses the script and returns a token' do
      peer = build_script('peer')
      run_family(peer)

      token = peer.acquire_pause

      expect(token).not_to be_nil
      expect(peer).to be_paused
      expect(responses).to eq([['peer', '--- Lich: peer paused.']])
    end

    it 'returns nil, leaving the existing pause alone, when the script is already paused' do
      peer = build_script('peer')
      run_family(peer)
      peer.pause

      expect(peer.acquire_pause).to be_nil
      expect(peer).to be_paused
      expect(peer.release_pause(nil)).to be(false)
      expect(peer).to be_paused
    end

    it 'gives every pause its own token' do
      peer = build_script('peer')
      run_family(peer)

      first = peer.acquire_pause
      expect(peer.release_pause(first)).to be(true)
      second = peer.acquire_pause

      expect(second).not_to be_nil
      expect(second).not_to equal(first)
      expect(peer.release_pause(first)).to be(false)
      expect(peer).to be_paused
      expect(peer.release_pause(second)).to be(true)
      expect(peer).not_to be_paused
    end

    it 'pauses the children too, like #pause, and skips the calling child' do
      parent = build_script('combat-trainer')
      caller_child = build_script('tendme')
      sibling = build_script('sibling')
      run_family(parent, caller_child, sibling, links: { caller_child => parent, sibling => parent })
      call_as(caller_child)

      token = parent.acquire_pause

      expect(token).not_to be_nil
      expect(parent).to be_paused
      expect(sibling).to be_paused
      expect(caller_child).not_to be_paused
    end
  end

  describe 'Script#release_pause' do
    it 'unpauses a script still in the pause the token names' do
      peer = build_script('peer')
      run_family(peer)
      token = peer.acquire_pause
      responses.clear

      expect(peer.release_pause(token)).to be(true)
      expect(peer).not_to be_paused
      expect(responses).to eq([['peer', '--- Lich: peer unpaused.']])
    end

    it 'leaves alone a script unpaused and paused again since (issue #2655)' do
      peer = build_script('peer')
      run_family(peer)
      token = peer.acquire_pause
      peer.unpause
      peer.pause
      responses.clear

      expect(peer.release_pause(token)).to be(false)
      expect(peer).to be_paused
      expect(responses).to be_empty
    end

    it 'does nothing, quietly, for a script something else already unpaused' do
      peer = build_script('peer')
      run_family(peer)
      token = peer.acquire_pause
      peer.unpause
      responses.clear

      expect(peer.release_pause(token)).to be(false)
      expect(peer).not_to be_paused
      expect(responses).to be_empty
    end

    it 'refuses a nil token, a token from another script, and an object claiming to match' do
      peer = build_script('peer')
      other = build_script('other')
      run_family(peer, other)
      peer.acquire_pause
      other_token = other.acquire_pause

      expect(peer.release_pause(nil)).to be(false)
      expect(peer.release_pause(other_token)).to be(false)
      impostor = Object.new
      impostor.define_singleton_method(:equal?) { |_other| true }
      impostor.define_singleton_method(:==) { |_other| true }
      expect(peer.release_pause(impostor)).to be(false)
      expect(peer).to be_paused
    end

    it 'does not release a pause written with paused= after the script was unpaused' do
      peer = build_script('peer')
      run_family(peer)
      token = peer.acquire_pause
      peer.unpause
      peer.paused = true

      expect(peer.release_pause(token)).to be(false)
      expect(peer).to be_paused
    end

    it 'restores the children the pause held, and not one that was paused again on its own' do
      parent = build_script('parent')
      held = build_script('held')
      repaused = build_script('repaused')
      run_family(parent, held, repaused, links: { held => parent, repaused => parent })
      token = parent.acquire_pause
      repaused.unpause
      repaused.pause

      expect(parent.release_pause(token)).to be(true)

      expect(parent).not_to be_paused
      expect(held).not_to be_paused
      expect(repaused).to be_paused
    end

    # The token check and the unpause must run under one monitor. Otherwise
    # a user's ;unpause and fresh ;pause could land between them, and
    # release_pause would undo the user's new pause. The check (equal? on
    # the script's token, the same object acquire_pause returned) starts the user's unpause+pause on another thread; every later
    # monitor lookup by release_pause then gives that thread time to finish.
    # Under one monitor it cannot finish (it waits for the monitor), so the
    # user's pause comes last and holds; with a gap after the check it would
    # finish first and release_pause would then unpause the user's pause.
    it "cannot undo a user's unpause and pause that race its check" do
      peer = build_script('peer')
      run_family(peer)
      token = peer.acquire_pause
      releaser = Thread.current
      user = nil
      token.define_singleton_method(:equal?) do |other|
        user ||= Thread.new do
          unpaused = peer.unpause
          peer.pause
          unpaused
        end
        super(other)
      end
      allow(peer).to receive(:pause_monitor).and_wrap_original do |original|
        user.join(0.3) if user && Thread.current.equal?(releaser) # bounded wait
        original.call
      end

      released = peer.release_pause(token)
      expect(user.join(2)).to be_truthy

      expect(released).to be(true)
      expect(user.value).to be(false) # the user's ;unpause found it running
      expect(peer).to be_paused
    end

    it 'cannot be undone by a release racing a fresh acquire on another thread' do
      peer = build_script('peer')
      run_family(peer)

      50.times do
        token = peer.acquire_pause
        expect(peer.release_pause(token)).to be(true)
        racer = Thread.new { peer.acquire_pause }
        stale = peer.release_pause(token)
        expect(racer.join(2)).to be_truthy
        fresh = racer.value

        expect(stale).to be(false)
        expect(fresh).not_to be_nil
        expect(peer).to be_paused
        expect(peer.release_pause(fresh)).to be(true)
      end
    end
  end

  describe 'DRC.safe_pause_list / DRC.safe_unpause_list' do
    before do
      # DRC names the top-level Script, which spec_helper stands in for;
      # point it at the real class for these examples.
      stub_const('Script', script_class)
      allow(drc).to receive(:pause)
      call_as(coordinator)
    end

    it 'still returns the paused Script objects for callers to hand back' do
      peer = build_script('peer')
      already = build_script('already', paused: true)
      exempt = build_script('exempt').tap { |s| s.no_pause_all = true }
      run_family(coordinator, peer, already, exempt)

      list = drc.safe_pause_list

      expect(list).to eq([peer])
      expect(list).to all(be_a(script_class))
      expect(coordinator).not_to be_paused
      expect(exempt).not_to be_paused
    end

    it 'resumes a script still in the pause it made' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      list = drc.safe_pause_list

      expect(drc.safe_unpause_list(list)).to be_truthy

      expect(peer).not_to be_paused
      expect($safe_pause_lock).not_to be_locked
      expect(drc_messages).to include('DRC: Unpausing ["peer"], tendme has finished.')
    end

    # The exact sequence from issue #2655.
    it "keeps the user's pause when the user unpaused and paused a script during the operation" do
      peer = build_script('peer')
      run_family(coordinator, peer)
      list = drc.safe_pause_list
      expect(list).to eq([peer])

      peer.unpause # ;u peer
      peer.pause   # ;p peer
      drc.safe_unpause_list(list)

      expect(peer).to be_paused
      expect($safe_pause_lock).not_to be_locked
      expect(drc_messages).to include('DRC: Leaving ["peer"] paused; their pause is not the one tendme made.')
      expect(drc_messages.grep(/Unpausing/)).to be_empty
    end

    it 'leaves running, without noise, a script a peer already unpaused' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      list = drc.safe_pause_list
      peer.unpause
      responses.clear

      drc.safe_unpause_list(list)

      expect(peer).not_to be_paused
      expect(responses).to be_empty
      expect(drc_messages).to include('DRC: tendme has finished.')
      expect(drc_messages.grep(/Unpausing|Leaving/)).to be_empty
    end

    it 'keeps the pause of another coordinator that unpaused a script and paused it again' do
      peer = build_script('peer')
      other_coordinator = build_script('buff-watcher')
      run_family(coordinator, peer, other_coordinator)
      list = drc.safe_pause_list

      # Another script resumes peer by name, then pauses it for its own work.
      drc.unpause_all_list(['peer'])
      call_as(other_coordinator)
      # (smart_pause_all ignores $safe_pause_lock, so it flags tendme too;
      # tendme's ignore_pause keeps it running.)
      expect(drc.smart_pause_all).to include('peer')
      call_as(coordinator)
      drc.safe_unpause_list(list)

      expect(peer).to be_paused
    end

    it 'resumes the scripts it still owns and keeps the ones paused again' do
      untouched = build_script('untouched')
      repaused = build_script('repaused')
      run_family(coordinator, untouched, repaused)
      list = drc.safe_pause_list
      repaused.unpause
      repaused.pause

      drc.safe_unpause_list(list)

      expect(untouched).not_to be_paused
      expect(repaused).to be_paused
      expect(drc_messages).to include('DRC: Unpausing ["untouched"], tendme has finished.')
      expect(drc_messages).to include('DRC: Leaving ["repaused"] paused; their pause is not the one tendme made.')
    end

    it 'leaves paused a script the user paused before the operation, even if it is handed back' do
      peer = build_script('peer')
      user_paused = build_script('user-paused', paused: true)
      run_family(coordinator, peer, user_paused)
      list = drc.safe_pause_list
      expect(list).to eq([peer])

      drc.safe_unpause_list(list + [user_paused])

      expect(peer).not_to be_paused
      expect(user_paused).to be_paused
    end

    it 'does not resume a script from a list kept from an earlier pause' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      stale = drc.safe_pause_list
      drc.safe_unpause_list(stale)
      peer.pause # the user's pause, after that operation finished

      fresh = drc.safe_pause_list
      expect(fresh).to eq([])
      drc.safe_unpause_list(stale)

      expect(peer).to be_paused
      expect($safe_pause_lock).not_to be_locked
    end

    it 'survives pause_all and unpause_all from another script during the operation' do
      peer = build_script('peer')
      bystander = build_script('bystander')
      other_coordinator = build_script('wand-watcher')
      run_family(coordinator, peer, bystander, other_coordinator)
      list = drc.safe_pause_list
      expect(list).to contain_exactly(peer, bystander, other_coordinator)
      other_coordinator.unpause

      call_as(other_coordinator)
      expect(drc.pause_all).to be(true)
      expect(drc.unpause_all).to be(true)
      call_as(coordinator)
      drc.safe_unpause_list(list)

      expect([peer, bystander, other_coordinator]).to all(satisfy { |s| !s.paused? })
    end

    it 'restores a listed parent and the children it held' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(coordinator, parent, child, links: { child => parent })
      list = drc.safe_pause_list
      expect(list).to eq([parent])
      expect(child).to be_paused

      drc.safe_unpause_list(list)

      expect(parent).not_to be_paused
      expect(child).not_to be_paused
    end

    it "keeps a child's own pause when the child was unpaused and paused during the operation" do
      parent = build_script('parent')
      child = build_script('child')
      run_family(coordinator, parent, child, links: { child => parent })
      list = drc.safe_pause_list
      child.unpause
      child.pause

      drc.safe_unpause_list(list)

      expect(parent).not_to be_paused
      expect(child).to be_paused
    end

    it 'lists and restores a child that comes before its parent in the running list' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(coordinator, child, parent, links: { child => parent })
      list = drc.safe_pause_list
      expect(list).to eq([child, parent])

      drc.safe_unpause_list(list)

      expect(parent).not_to be_paused
      expect(child).not_to be_paused
    end

    it 'does not pause its own parent-held caller when called from a child (tendme under combat-trainer)' do
      parent = build_script('combat-trainer')
      run_family(parent, coordinator, links: { coordinator => parent })
      list = drc.safe_pause_list
      expect(list).to eq([parent])
      expect(coordinator).not_to be_paused

      drc.safe_unpause_list(list)

      expect(parent).not_to be_paused
    end

    it 'skips a script that exited during the operation' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      finished = Queue.new
      exiting = subscript_class.start(parent: peer) { finished.pop }
      script_class.class_variable_set(:@@running, [coordinator, peer, exiting])
      expect(peer.unregister_child(exiting)).to be_truthy
      list = drc.safe_pause_list
      expect(list).to include(exiting)

      exiting.kill
      expect(exiting.join(2)).to equal(exiting)
      responses.clear
      drc.safe_unpause_list(list)

      expect(exiting).not_to be_paused
      expect(responses).not_to include([exiting.name, "--- Lich: #{exiting.name} unpaused."])
      expect(peer).not_to be_paused
      expect($safe_pause_lock).not_to be_locked
    end

    it 'clears its tokens and lock so the next caller starts fresh' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      first = drc.safe_pause_list
      peer.unpause
      peer.pause
      drc.safe_unpause_list(first)
      peer.unpause

      second = drc.safe_pause_list
      expect(second).to eq([peer])
      drc.safe_unpause_list(second)

      expect(peer).not_to be_paused
      expect(drc.instance_variable_get(:@safe_pause_tokens)).to be_nil
    end

    it 'does nothing and returns false on a thread that does not hold the lock' do
      peer = build_script('peer')
      run_family(coordinator, peer)
      list = drc.safe_pause_list
      result = Thread.new { drc.safe_unpause_list(list) }
      expect(result.join(2)).to be_truthy

      expect(result.value).to be(false)
      expect(peer).to be_paused
      expect($safe_pause_lock).to be_owned
    end
  end
end
