# frozen_string_literal: true

require 'timeout'
require_relative '../../spec_helper'
require_relative '../../../lib/common/limitedarray'
require_relative '../../../lib/common/feature_flags'
require_relative '../../../lib/common/downstreamhook'
require_relative '../../../lib/common/upstreamhook'

# Script#pause and #unpause pass a pause on to child scripts (issue #2646).
RSpec.describe 'Lich::Common::Script pause and child scripts' do
  let(:script_class) { Lich::Common::Script }
  let(:subscript_class) { Lich::Common::SubScript }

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
    script_class.class_variable_set(:@@running, [])
    script_class.class_variable_set(:@@stopping, [])
    allow(Lich).to receive(:log)
    allow(Lich::Common::FeatureFlags).to receive(:enabled?).with(:script_kill_metrics).and_return(false)
    allow_any_instance_of(script_class).to receive(:report_errors) { |_script, &block| block.call }
    allow(script_class).to receive(:current_without_pause).and_return(nil)
  end

  after do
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
    end
  end

  # Registers each script as running, then links each child to its parent.
  #
  # @param links [Hash{Script => Script}] child => parent
  def run_family(*scripts, links: {})
    script_class.class_variable_set(:@@running, scripts)
    links.each { |child, parent| expect(parent.register_child(child)).to equal(child) }
  end

  def responses
    @responses ||= []
  end

  def capture_responses(*scripts)
    scripts.each do |script|
      allow(script).to receive(:respond) { |message| responses << message }
    end
  end

  describe '#pause' do
    it 'pauses the running children and leaves unparented scripts alone' do
      parent = build_script('parent')
      child = build_script('child')
      unrelated = build_script('unrelated')
      run_family(parent, child, unrelated, links: { child => parent })

      expect(parent.pause).to be(true)

      expect(parent).to be_paused
      expect(child).to be_paused
      expect(unrelated).not_to be_paused
    end

    it 'passes the pause down to grandchildren' do
      grandparent = build_script('grandparent')
      parent = build_script('parent')
      child = build_script('child')
      run_family(grandparent, parent, child, links: { parent => grandparent, child => parent })

      grandparent.pause

      expect([grandparent, parent, child]).to all(be_paused)
    end

    it 'does not pause the child that is making the call' do
      parent = build_script('parent')
      caller_child = build_script('tendme')
      sibling = build_script('sibling')
      run_family(parent, caller_child, sibling, links: { caller_child => parent, sibling => parent })
      allow(script_class).to receive(:current_without_pause).and_return(caller_child)

      parent.pause

      expect(parent).to be_paused
      expect(caller_child).not_to be_paused
      expect(sibling).to be_paused
    end

    it 'does not pause a grandchild that pauses its grandparent' do
      grandparent = build_script('hunting-buddy')
      parent = build_script('combat-trainer')
      caller_child = build_script('tendme')
      run_family(grandparent, parent, caller_child, links: { parent => grandparent, caller_child => parent })
      allow(script_class).to receive(:current_without_pause).and_return(caller_child)

      grandparent.pause

      expect(grandparent).to be_paused
      expect(parent).to be_paused
      expect(caller_child).not_to be_paused
    end

    it 'skips its own thread when a real subscript pauses its parent' do
      allow(script_class).to receive(:current_without_pause).and_call_original
      parent = build_script('parent')
      script_class.class_variable_set(:@@running, [parent])
      paused_parent = Queue.new
      release = Queue.new
      child = subscript_class.start(parent: parent) do
        paused_parent << parent.pause
        release.pop
      end

      expect(Timeout.timeout(2) { paused_parent.pop }).to be(true)
      expect(parent).to be_paused
      expect(child).not_to be_paused

      release << true
      expect(child.join(2)).to equal(child)
    end

    it 'returns false and pauses no children when already paused' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child, links: { child => parent })
      parent.paused = true
      capture_responses(parent, child)

      expect(parent.pause).to be(false)

      expect(child).not_to be_paused
      expect(responses).to eq(['--- Lich: parent is already paused.'])
    end

    it 'does not announce a child that was already paused on its own' do
      parent = build_script('parent')
      child = build_script('child', paused: true)
      run_family(parent, child, links: { child => parent })
      capture_responses(parent, child)

      expect(parent.pause).to be(true)

      expect(responses).to eq(['--- Lich: parent paused.'])
    end

    it 'announces each script it pauses' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child, links: { child => parent })
      capture_responses(parent, child)

      parent.pause

      expect(responses).to eq(['--- Lich: parent paused.', '--- Lich: child paused.'])
    end
  end

  describe 'no_pause_all children' do
    it 'leaves running a child that set no_pause_all itself' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child, links: { child => parent })
      child.no_pause_all = true

      parent.pause

      expect(child).not_to be_paused
    end

    it 'pauses a child that inherited no_pause_all from its parent' do
      parent = build_script('daemon')
      parent.no_pause_all = true
      child = build_script('child')
      run_family(parent, child, links: { child => parent })
      expect(child.no_pause_all).to be(true)

      parent.pause

      expect(child).to be_paused
    end

    it 'does not hold a self-exempt child adopted while the parent is paused' do
      parent = build_script('parent')
      child = build_script('child')
      child.no_pause_all = true
      run_family(parent, child)
      parent.pause

      parent.register_child(child)

      expect(child).not_to be_paused
    end
  end

  describe 'a child adopted while its parent is paused' do
    it 'starts paused and held when registered, and is restored with the parent' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child)
      parent.pause

      expect(parent.register_child(child)).to equal(child)

      expect(child).to be_paused
      expect(child.paused_by_parent?).to be(true)
      parent.unpause
      expect(child).not_to be_paused
    end

    it 'is paused by the cascade before it is published to the running list' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent)
      expect(parent.__send__(:__adopt_child, child)).to equal(child)
      expect(child).not_to be_running

      parent.pause

      expect(child).to be_paused
    end

    it 'announces an unnamed subscript once it has its name, not before' do
      allow(script_class).to receive(:current_without_pause).and_call_original
      announced = Queue.new
      allow_any_instance_of(subscript_class).to receive(:respond) { |script, message| announced << [script, message] }
      parent = build_script('parent')
      run_family(parent)
      parent.pause

      child = subscript_class.start(parent: parent) { nil }
      sleep 0.2
      messages = []
      messages << announced.pop until announced.empty?

      expect(messages).to eq([[child, "--- Lich: #{child.name} paused."]])
      expect(child.name).to match(/\Asubscript\d+\z/)
      parent.unpause
      expect(child.join(2)).to equal(child)
    end

    it 'does not run a real subscript body until the parent is unpaused' do
      allow(script_class).to receive(:current_without_pause).and_call_original
      parent = build_script('parent')
      run_family(parent)
      parent.pause
      ran = Queue.new

      child = subscript_class.start(parent: parent) { ran << true }
      sleep 0.2
      expect(child).to be_paused
      expect(ran).to be_empty

      parent.unpause
      expect(Timeout.timeout(2) { ran.pop }).to be(true)
      expect(child.join(2)).to equal(child)
    end
  end

  describe '#unpause' do
    it 'restores the children its pause paused' do
      grandparent = build_script('grandparent')
      parent = build_script('parent')
      child = build_script('child')
      run_family(grandparent, parent, child, links: { parent => grandparent, child => parent })
      grandparent.pause

      expect(grandparent.unpause).to be(true)

      expect([grandparent, parent, child]).to all(satisfy { |script| !script.paused? })
    end

    it 'leaves a child paused that was paused before its parent' do
      parent = build_script('parent')
      child = build_script('child', paused: true)
      run_family(parent, child, links: { child => parent })

      parent.pause
      parent.unpause

      expect(parent).not_to be_paused
      expect(child).to be_paused
    end

    it 'skips, without a message, a child that was unpaused on its own' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child, links: { child => parent })
      parent.pause
      child.unpause
      capture_responses(parent, child)

      parent.unpause

      expect(child).not_to be_paused
      expect(responses).to eq(['--- Lich: parent unpaused.'])
    end

    it 'skips a child that stopped while its parent was paused' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child, links: { child => parent })
      parent.pause
      script_class.class_variable_set(:@@running, [parent])
      capture_responses(parent, child)

      parent.unpause

      expect(responses).to eq(['--- Lich: parent unpaused.'])
    end

    it 'leaves paused a child that was unpaused, then paused again, on its own' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child, links: { child => parent })
      parent.pause
      child.unpause
      child.pause

      parent.unpause

      expect(child).to be_paused
    end

    it 'restores the children a cascade reached before it was cut short' do
      parent = build_script('parent')
      first = build_script('first')
      second = build_script('second')
      run_family(parent, first, second, links: { first => parent, second => parent })
      allow(second).to receive(:__pause).and_raise(Interrupt)

      expect { parent.pause }.to raise_error(Interrupt)
      expect(first).to be_paused

      parent.unpause
      expect(first).not_to be_paused
    end

    it 'drops its hold on a child removed while still running' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child, links: { child => parent })
      parent.pause

      parent.unregister_child(child)
      expect(child.paused_by_parent?).to be(false)
      child.unpause
      child.pause
      parent.unpause

      expect(child).to be_paused
    end

    it 'makes unregister_child wait until a pause has passed through the children' do
      parent = build_script('parent')
      child = build_script('child')
      other = build_script('other')
      run_family(parent, child, other, links: { child => parent, other => parent })
      entered = Queue.new
      release = Queue.new
      allow(child).to receive(:__pause).and_wrap_original do |original, *args, **kwargs|
        entered << true
        release.pop
        original.call(*args, **kwargs)
      end

      pauser = Thread.new { parent.pause }
      Timeout.timeout(2) { entered.pop }
      remover = Thread.new { parent.unregister_child(other) }
      sleep 0.1
      expect(remover).to be_alive

      release << true
      expect(pauser.join(2)).to be_truthy
      expect(remover.join(2)).to be_truthy
      expect(parent.child_scripts).to eq([child])
    end

    it 'returns false when not paused' do
      parent = build_script('parent')
      run_family(parent)

      expect(parent.unpause).to be(false)
    end

    it 'does not unpause a child again on a later pause and unpause' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child, links: { child => parent })
      parent.pause
      parent.unpause
      child.pause

      parent.pause
      parent.unpause

      expect(child).to be_paused
    end

    it 'makes an unpause on another thread wait until the pause has reached every child' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child, links: { child => parent })
      entered = Queue.new
      release = Queue.new
      allow(child).to receive(:__pause).and_wrap_original do |original, *args, **kwargs|
        entered << true
        release.pop
        original.call(*args, **kwargs)
      end

      pauser = Thread.new { parent.pause }
      Timeout.timeout(2) { entered.pop }
      unpauser = Thread.new { parent.unpause }
      sleep 0.1
      expect(unpauser).to be_alive

      release << true
      expect(pauser.join(2)).to be_truthy
      expect(unpauser.join(2)).to be_truthy
      expect(parent).not_to be_paused
      expect(child).not_to be_paused
    end
  end

  describe '#paused_by_parent?' do
    it 'is true while the paused parent holds the child' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child, links: { child => parent })

      expect(child.paused_by_parent?).to be(false)
      parent.pause
      expect(child.paused_by_parent?).to be(true)
      parent.unpause
      expect(child.paused_by_parent?).to be(false)
    end

    it 'is false for a child paused on its own' do
      parent = build_script('parent')
      child = build_script('child', paused: true)
      run_family(parent, child, links: { child => parent })
      parent.pause

      expect(child.paused_by_parent?).to be(false)
    end

    it 'is false for a child unpaused on its own while the parent stays paused' do
      parent = build_script('parent')
      child = build_script('child')
      run_family(parent, child, links: { child => parent })
      parent.pause
      child.unpause

      expect(child.paused_by_parent?).to be(false)
    end

    it 'is false for a script with no parent' do
      expect(build_script('alone', paused: true).paused_by_parent?).to be(false)
    end
  end
end
