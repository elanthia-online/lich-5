# frozen_string_literal: true

require_relative '../../spec_helper'
require_relative '../../../lib/common/limitedarray'
require_relative '../../../lib/common/feature_flags'
# The real hook classes, so the ScriptDeath cleanup the kill path runs
# resolves against real registries rather than the spec_helper mocks.
require_relative '../../../lib/common/downstreamhook'
require_relative '../../../lib/common/upstreamhook'
require_relative '../../../lib/common/client_commands'
require File.join(LIB_DIR, 'dragonrealms', 'commons', 'common-travel.rb')

# The player's ;kill against a real Lich::Common::Script (#2657): the mark
# ClientCommands.kill_from_client sets is the one DRCT.walk_to reads, it
# reaches Lich's exit line, and Script.kill(name) sets the same mark while a
# plain Script#kill (stop_script, a script ending by itself) does not.
RSpec.describe 'Lich::Common::ClientCommands.kill_from_client with a real Script' do
  let(:script_class) { Lich::Common::Script }
  let(:lines) { [] }

  before(:context) do
    require_relative '../../../lib/common/script'
  end

  after(:context) do
    %i[SubScript ExecScript WizardScript Script Scripting TRUSTED_SCRIPT_BINDING].each do |const_name|
      Lich::Common.send(:remove_const, const_name) if Lich::Common.const_defined?(const_name, false)
    end
    $LOADED_FEATURES.delete_if { |path| path.end_with?('/lib/common/script.rb') }
  end

  around(:each) do |example|
    previous_char = $clean_lich_char
    $clean_lich_char = ';'
    example.run
  ensure
    $clean_lich_char = previous_char
  end

  before do
    script_class.class_variable_set(:@@running, [])
    script_class.class_variable_set(:@@stopping, [])
    Lich::Common::DownstreamHook.class_variable_set(:@@downstream_hooks, {})
    Lich::Common::DownstreamHook.class_variable_set(:@@downstream_hook_sources, {})
    Lich::Common::DownstreamHook.class_variable_set(:@@downstream_hook_owners, {})
    Lich::Common::DownstreamHook.class_variable_set(:@@downstream_hook_persist, {})
    Lich::Common::UpstreamHook.class_variable_set(:@@upstream_hooks, {})
    Lich::Common::UpstreamHook.class_variable_set(:@@upstream_hook_sources, {})
    Lich::Common::UpstreamHook.class_variable_set(:@@upstream_hook_owners, {})
    Lich::Common::UpstreamHook.class_variable_set(:@@upstream_hook_persist, {})
    allow(Lich).to receive(:log)
    allow(Lich::Common::FeatureFlags).to receive(:enabled?).with(:script_kill_metrics).and_return(false)
  end

  after do
    script_class.class_variable_set(:@@running, [])
    script_class.class_variable_set(:@@stopping, [])
  end

  # A registered, not-quiet go2 whose exit line is collected in +lines+.
  def running_go2
    script = script_class.allocate.tap do |s|
      { name: 'go2', custom: false, quiet: false, thread_group: ThreadGroup.new, die_with: [],
        paused: false, at_exit_procs: [], downstream_buffer: [], upstream_buffer: [],
        match_stack_labels: [], match_stack_strings: [], killer_mutex: Mutex.new,
        killed_externally: false, kill_source: nil }.each { |ivar, value| s.instance_variable_set(:"@#{ivar}", value) }
      allow(s).to receive(:report_errors) { |&blk| blk.call }
      allow(s).to receive(:respond) { |line| lines << line }
    end
    script_class.class_variable_get(:@@running) << script
    script
  end

  # Waits, bounded, for +script+'s teardown to finish.
  def expect_stopped(script)
    expect(script.join(5)).to be(script)
    expect(script_class.list).not_to include(script)
  end

  def killed_externally?(script)
    Lich::DragonRealms::DRCT.send(:go2_killed_externally?, script)
  end

  it "marks the script, stops it, and names the player's command in the exit line" do
    go2 = running_go2
    Lich::Common::ClientCommands.send(:kill_from_client, go2, 'kill go2')

    expect_stopped(go2)
    expect(go2.killed_externally).to be(true)
    expect(killed_externally?(go2)).to be(true)
    expect(lines).to eq(['--- Lich: go2 was killed. (;kill go2)'])
  end

  it 'is private to the ;command handlers' do
    expect(Lich::Common::ClientCommands).not_to respond_to(:kill_from_client)
  end

  it 'leaves a plain Script#kill (stop_script, or go2 ending by itself) unmarked' do
    go2 = running_go2
    go2.kill

    expect_stopped(go2)
    expect(killed_externally?(go2)).to be(false)
    expect(lines).to eq(['--- Lich: go2 has exited.'])
  end

  it 'reads Script.kill(name) as an external kill too' do
    go2 = running_go2
    expect(script_class.kill('go2')).to be(true)

    expect_stopped(go2)
    expect(killed_externally?(go2)).to be(true)
    expect(lines.size).to eq(1)
    expect(lines.first).to start_with('--- Lich: go2 was killed. (')
  end
end
