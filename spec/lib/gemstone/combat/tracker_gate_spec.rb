# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'gemstone/combat/processor'

# The tracker's two chunk filters (the downstream hook's creature-link gate
# and Tracker.process's relevance check) run before the processor. A move
# into an empty room must still reach the processor so it forgets running
# spells, and so must a Sandstorm surge whose rounds link no creature.
RSpec.describe 'Combat::Tracker chunk gates' do
  let(:tracker) { Lich::Gemstone::Combat::Tracker }
  let(:processed) { [] }
  let(:hook) { @hook }

  around do |example|
    store_feature = File.expand_path('common/db_store.rb', LIB_DIR)
    store_preloaded = $LOADED_FEATURES.include?(store_feature)
    example.run
  ensure
    $LOADED_FEATURES.delete(store_feature) unless store_preloaded
  end

  before do
    stub_const('Lich::Gemstone::Combat::Tracker', Module.new)
    stub_const('Lich::Common::DB_Store', Module.new)
    allow(Thread).to receive(:new).and_return(nil)
    load File.join(LIB_DIR, 'gemstone/combat/tracker.rb')
    allow(Thread).to receive(:new).and_call_original
    allow(Lich::Gemstone::Combat::Processor).to receive(:process) { |chunk, **_| processed << chunk }
    tracker.instance_variable_set(:@settings, tracker::DEFAULT_SETTINGS.merge(max_threads: 0, enabled: true))
    tracker.instance_variable_set(:@initialized, true)
    tracker.instance_variable_set(:@enabled, true)
    tracker.instance_variable_set(:@buffer, [])
    captured = nil
    stub_const('DownstreamHook', Module.new)
    allow(DownstreamHook).to receive(:add) { |_name, action, **_| captured = action }
    tracker.send(:add_downstream_hook)
    @hook = captured
  end

  def feed(*lines) = lines.each { |line| hook.call(line) }
  def prompt = '<prompt time="1795887200">&gt;</prompt>'

  it 'passes a move into a room with no creatures' do
    feed("<nav rm='13041132'/>", '[Kresh Warrens, Chute - 34194] (13041132)', 'Obvious exits: northeast, south', prompt)
    expect(processed.size).to eq(1)
  end

  it 'passes a Sandstorm surge whose rounds link no creature (real lines)' do
    feed('The sandstorm surges, flinging another wall of stinging sand across the area!',
         '[SMR result: 215 (Open d100: 64, Bonus: 69)]',
         'The sandstorm scours a disfigured hive thrall with a blast of sand!', prompt)
    expect(processed.size).to eq(1)
  end

  # Real closing lines from GS4 logs; each arrives in a chunk of its own.
  [
    'The sandstorm blows itself out, and the last of the windblown sand settles to the ground.',
    'Terrible silence blankets the area as the meteors cease to fall.',
    'The air clears as the deadly volley of arrows abates.'
  ].each do |closing|
    it "passes a chunk holding only a closing line: #{closing[0, 40]}..." do
      feed(closing, prompt)
      expect(processed.size).to eq(1)
    end
  end

  # Through the real hook and the real processor: the cast, then the closing
  # line alone in its chunk, which must end the storm.
  it 'ends a running storm when its closing line arrives alone (cast, close, through the hook)' do
    allow(Lich::Gemstone::Combat::Processor).to receive(:process).and_call_original
    stub_const('Lich::Common::Events', Module.new)
    allow(Lich::Common::Events).to receive(:emit)
    allow(Lich::Common::Events).to receive(:any_for?).and_return(false)
    stub_const('Lich::Gemstone::Combat::Creature', Class.new do
      define_singleton_method(:in_room) { |*_filters| [] }
      define_singleton_method(:[]) { |_id| nil }
    end)
    processor = Lich::Gemstone::Combat::Processor
    %i[@running_spells @spell_victims_dead @running_room @death_watch @death_announced].each { |iv| processor.instance_variable_set(iv, nil) }
    storms = -> { (processor.instance_variable_get(:@running_spells) || {}).keys.select { |(spell, _)| spell == :sandstorm } }

    feed('Sand bursts from the ground at your feet, spiraling up on a rising wind as it builds into a shrieking cyclone that engulfs the area!',
         '[SMR result: 215 (Open d100: 64, Bonus: 69)]',
         'The sandstorm scours a disfigured hive thrall with a blast of sand!', '   ... 70 points of damage!',
         '<prompt time="1795887200">&gt;</prompt>')
    expect(storms.call).to eq([%i[sandstorm self]])
    feed('The sandstorm blows itself out, and the last of the windblown sand settles to the ground.', '<prompt time="1795887205">&gt;</prompt>')
    expect(storms.call).to be_empty
  end

  it 'forgets the running spells and their room when tracking is enabled again' do
    processor = Lich::Gemstone::Combat::Processor
    processor.instance_variable_set(:@running_room, '13041131')
    processor.instance_variable_set(:@running_spells, { %i[sandstorm self] => { owner: :self, target: nil, at: 1.0 } })
    tracker.instance_variable_set(:@enabled, false)
    allow(tracker).to receive(:save_settings)
    tracker.enable!
    expect([processor.instance_variable_get(:@running_room), processor.instance_variable_get(:@running_spells)]).to eq([nil, {}])
  end

  it 'passes our own preparation and cast roundtime, which say whose vine sprouts next (real lines)' do
    feed("<spell exist='spell'>Tangleweed</spell>A haze of black mist gathers around you as you prepare Tangleweed...",
         'Your spell is ready.', prompt)
    feed('Cast Roundtime 1 Second.', prompt)
    expect(processed.size).to eq(2)
  end

  it 'passes a vine sprouting where its first lash finds no creature (real lines)' do
    feed('A <a exist="248614350" noun="briar">violently lashing emerald briar</a> bestrewn with unnaturally sharp spikes ' + 'suddenly sprouts from the ground and begins to thrash about violently!',
         'The <a exist="248614350" noun="briar">lashing emerald briar</a> lashes out, but is unable to grasp ahold of anything.', prompt)
    expect(processed.size).to eq(1)
  end

  it 'still drops a chunk with no combat in it' do
    feed('You feel more refreshed.', prompt)
    expect(processed).to be_empty
  end
end
