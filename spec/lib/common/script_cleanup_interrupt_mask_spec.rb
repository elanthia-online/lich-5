# frozen_string_literal: true

require 'timeout'
require_relative '../../spec_helper'
require_relative '../../../lib/common/limitedarray'
require_relative '../../../lib/common/feature_flags'
require_relative '../../../lib/common/downstreamhook'
require_relative '../../../lib/common/upstreamhook'

# Script#kill builds its cleanup thread inside its own
# Thread.handle_interrupt(Exception => :never) block, and a new thread inherits
# the interrupt mask of the thread that creates it. Without a reset, before_dying
# callbacks on that thread cannot be interrupted by Timeout, and the threads of
# scripts they start inherit whatever mask the kill caller held, so a caller that
# deferred kills with Object => :never leaves those scripts unkillable
# (issue #2804).
#
# Every example runs the real Script and SubScript lifecycle: real worker
# threads, the real Script#kill, before_dying registered with Script#at_exit.
# Only the output sinks are stubbed. Ordering uses Queues, and every wait has a
# count cap and a deadline.
RSpec.describe 'Lich::Common::Script cleanup interrupt mask' do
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
    reset_registry
    allow(Lich).to receive(:log)
    allow(Lich::Common::FeatureFlags).to receive(:enabled?).with(:script_kill_metrics).and_return(false)
    allow_any_instance_of(script_class).to receive(:report_errors) { |_script, &block| block.call }
    allow_any_instance_of(script_class).to receive(:respond)
    @gates = []
  end

  after do
    # Free every parked thread first, so no kill below waits on one. A thread
    # whose kill was held off finishes its body once released.
    @gates.each { |gate| 3.times { gate << :released } }
    script_class.list.each { |script| script.kill_sync(context: :shutdown, timeout: 2) if script.running? }
    reset_registry
  end

  def reset_registry
    script_class.class_variable_set(:@@running, [])
    script_class.class_variable_set(:@@stopping, [])
    script_class.class_variable_set(:@@startup_reservations, {})
    script_class.class_variable_set(:@@shutdown_started, false)
  end

  # Timeout applied inside before_dying and inside the scripts it starts.
  def timeout_seconds = 0.05

  # How long a parked wait lasts when no Timeout interrupts it. Long enough
  # that a wait which ran to the end cannot pass for a timeout.
  def uninterrupted_wait_seconds = 1

  # @return [Queue] a queue a parked thread pops; released in teardown
  def gate
    Queue.new.tap { |queue| @gates << queue }
  end

  # Pops +queue+, failing the example instead of hanging.
  def take(queue, what)
    value = queue.pop(timeout: 5)
    raise "timed out waiting for #{what}" if value.nil?

    value
  end

  # Polls a condition no queue can signal (thread liveness), with a count cap
  # and a deadline.
  #
  # @return [Boolean] whether the condition held before the cap or deadline
  def eventually(cap: 2000, deadline: 2)
    limit = Process.clock_gettime(Process::CLOCK_MONOTONIC) + deadline
    cap.times do
      return true if yield
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > limit

      sleep 0.001
    end
    false
  end

  # Runs a wait that only a Timeout can end early and reports what happened.
  #
  # @return [Hash] :outcome (:timed_out or :ran_to_end) and :pending, whether an
  #   interrupt was still held off on this thread afterwards
  def timed_wait
    hold = gate
    outcome =
      begin
        Timeout.timeout(timeout_seconds) do
          hold.pop(timeout: uninterrupted_wait_seconds)
          :ran_to_end
        end
      rescue Timeout::Error
        :timed_out
      end
    { :outcome => outcome, :pending => Thread.pending_interrupt? }
  end

  # A real script that idles until it is killed.
  def idle_script
    idle = gate
    subscript_class.start(parent: nil) { idle.pop }
  end

  # Starts a real top-level script from the current thread and waits for its
  # worker to run.
  #
  # @return [Array(SubScript, Thread)] the script and its worker thread
  def start_parked_script
    hold = gate
    worker = Queue.new
    script = subscript_class.start(parent: nil) do
      worker << Thread.current
      hold.pop
    end
    [script, take(worker, 'the started script to run')]
  end

  # Kills +script+, optionally from inside an outer Object => :never block,
  # which is how a caller holds off kills of its own thread.
  def kill_script(script, defer_kills:, **options)
    if defer_kills
      Thread.handle_interrupt(Object => :never) { script.kill(**options) }
    else
      script.kill(**options)
    end
  end

  def expect_timed_out(result)
    expect(result[:outcome]).to eq(:timed_out)
    expect(result[:pending]).to be(false), 'an interrupt was left pending on the thread'
  end

  describe 'the async cleanup thread' do
    [false, true].each do |defer_kills|
      context(defer_kills ? 'when the kill caller holds off kills with Object => :never' : 'when the kill caller has no mask') do
        it 'lets Timeout interrupt before_dying' do
          parent = idle_script
          results = Queue.new
          parent.at_exit { results << timed_wait }

          kill_script(parent, :defer_kills => defer_kills)

          expect_timed_out(take(results, 'before_dying to report'))
        end

        it 'lets Timeout interrupt a script started by before_dying' do
          parent = idle_script
          results = Queue.new
          parent.at_exit { subscript_class.start(parent: nil) { results << timed_wait } }

          kill_script(parent, :defer_kills => defer_kills)

          expect_timed_out(take(results, 'the started script to report'))
        end

        it 'stops a script started by before_dying with one kill' do
          parent = idle_script
          started = Queue.new
          parent.at_exit { started << start_parked_script }

          kill_script(parent, :defer_kills => defer_kills)
          child, worker = take(started, 'before_dying to start a script')
          child.kill

          # A held-off Thread#kill leaves the worker alive while the script
          # still reports it is stopping, so judge by the thread, not running?.
          expect(eventually { !worker.alive? }).to be(true), 'the started script survived its kill'
          expect(eventually { !child.running? }).to be(true)
        end
      end
    end

    it 'lets a fallback kill stop the cleanup thread while it waits at its start gate' do
      parent = idle_script
      cleanup_threads = Queue.new
      entrants = Queue.new
      # Ownership transfer fails after the cleanup thread exists, so Script#kill
      # kills that thread and runs the cleanup inline instead.
      allow(parent).to receive(:__attach_cleanup_worker) do |thread|
        cleanup_threads << thread
        raise ThreadError, 'injected ownership failure'
      end
      allow(parent).to receive(:__run_kill_cleanup).and_wrap_original do |original, **kwargs|
        entrants << Thread.current
        original.call(**kwargs)
      end
      # Script#kill logs the fallback right after it kills the cleanup thread
      # and before it releases the gate, so the thread is still at its gate.
      died_at_gate = Queue.new
      allow(parent).to receive(:__log_kill_thread_fallback).and_wrap_original do |original, error|
        thread = take(cleanup_threads, 'the cleanup thread')
        died_at_gate << [thread, eventually { !thread.alive? }]
        original.call(error)
      end

      kill_script(parent, :defer_kills => true)
      cleanup_thread, dead_before_release = take(died_at_gate, 'the fallback kill')

      expect(dead_before_release).to be(true), 'the cleanup thread outlived its kill at the gate'
      expect(eventually { !cleanup_thread.alive? }).to be(true)
      expect(parent).not_to be_running
      ran_cleanup = []
      ran_cleanup << entrants.pop until entrants.empty?
      expect(ran_cleanup).not_to include(cleanup_thread),
                                 'the killed cleanup thread went on to run the cleanup body'
    end
  end

  describe 'inline cleanup (async: false)' do
    it 'lets Timeout interrupt before_dying' do
      parent = idle_script
      results = Queue.new
      parent.at_exit { results << timed_wait }

      kill_script(parent, :defer_kills => false, :async => false)

      expect_timed_out(take(results, 'before_dying to report'))
    end

    it 'stops a script started by before_dying with one kill' do
      parent = idle_script
      started = Queue.new
      parent.at_exit { started << start_parked_script }

      kill_script(parent, :defer_kills => false, :async => false)
      child, worker = take(started, 'before_dying to start a script')
      child.kill

      expect(eventually { !worker.alive? }).to be(true), 'the started script survived its kill'
      expect(eventually { !child.running? }).to be(true)
    end
  end
end
