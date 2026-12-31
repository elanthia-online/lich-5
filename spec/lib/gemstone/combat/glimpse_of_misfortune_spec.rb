# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'gemstone/combat/parser'
require 'gemstone/combat/processor'

# Glimpse of Misfortune (730): each creature reflected in the rift wards once at
# the cast and again when the rift shatters 3 seconds later, in its own chunk.
# Lines are from GS4 XML logs (2026-12-31), the player's name replaced.
RSpec.describe Lich::Gemstone::Combat::Processor do
  before do
    stub_const('Lich::Gemstone::Combat::Tracker', Module.new)
    allow(Lich::Gemstone::Combat::Tracker).to receive(:settings).and_return(
      track_statuses: false, track_ucs: false, emit_attacks: true, track_damage: true, track_wounds: false
    )
    allow(Lich::Gemstone::Combat::Tracker).to receive(:debug?).and_return(false)
    stub_const('Lich::Common::Events', Module.new)
    allow(Lich::Common::Events).to receive(:emit)
    allow(Lich::Common::Events).to receive(:any_for?).with('combat.attack').and_return(false)
    %i[@death_watch @death_announced @held_cast @held_pre_flares @deferred_emits @running_spells @spell_victims_dead @running_room].each do |iv|
      described_class.instance_variable_set(iv, nil)
    end
  end

  def bolded(id, noun, name) = %(<pushBold/>a <a exist="#{id}" noun="#{noun}">#{name}</a><popBold/>)
  def prompt(t) = %(<prompt time="#{t}">&gt;</prompt>)
  def rift(lines) = described_class.parse_events(lines, include_attack_events: true).select { |e| e[:name] == :glimpse_of_misfortune }
  def whose(e) = e[:foreign_caster] ? :theirs : (e[:unowned] ? :nobodys : :ours)

  let(:mutant) { bolded(16_364_001, 'mutant', 'squamous reptilian mutant') }
  let(:disciple) { bolded(16_364_002, 'disciple', 'flayed gigas disciple') }
  let(:mage) { '<a exist="-10000001" noun="Mage">Mage</a>' }
  let(:his) { '<a exist="-10000001" noun="Mage">his</a>' }
  let(:our_cast) do
    ["You gesture at #{mutant}.",
     'You run your hand through the air, and the world splits along the line of your fingers.  A sheet of black mirror hangs where the seam opened, its surface as smooth and dark as a still pool at midnight.']
  end
  let(:their_cast) do
    ["#{mage} gestures at #{mutant}.",
     "#{mage} runs #{his} hand through the air, and a sheet of black mirror splits open in its wake and hangs where the seam opened, its surface as smooth and dark as a still pool at midnight."]
  end
  let(:reflections) do
    ["The reflection of #{mutant} fades into view of the black surface.",
     '  CS: +513 - TD: +514 + CvA: +25 + d100: +7 == +31',
     '  Warded off!',
     "#{mutant} quickly turns away from the rift, her reflection fading away in response.",
     "The reflection of #{disciple} fades into view of the black surface.",
     '  CS: +513 - TD: +506 + CvA: +19 + d100: +97 == +123',
     '  Warding failed!',
     "The reflection of #{disciple} lingers in the black surface, something unnatural about its expression.",
     "Fine, dark threads of fate briefly shimmer around #{disciple} before unraveling into nothingness."]
  end
  let(:our_shatter) { 'You clench your fist in a twisting motion.  The black rift shatters with the reverberating sound of splintering glass as shards of darkness burst outward!' }
  let(:their_shatter) { "#{mage} clenches #{his} fist in a twisting motion.  The black rift shatters with the reverberating sound of splintering glass as shards of darkness burst outward!" }
  let(:shards) do
    ["Glossy black shards scream toward #{mutant}!",
     '  CS: +513 - TD: +514 + CvA: +25 + d100: +61 == +85',
     '  Warded off!',
     "The shards whistle past #{mutant}.",
     '',
     "Glossy black shards scream toward #{disciple}!",
     '  CS: +513 - TD: +506 + CvA: +19 + 21 + d79: +73 == +120',
     '  Warding failed!',
     "Jagged shards shred #{disciple}!",
     '   ... 22 points of damage!']
  end

  it 'opens one event per creature at the cast, each with its own roll' do
    events = rift([*our_cast, *reflections, prompt(100)])
    expect(events.map { |e| [e[:target][:id], e[:resolutions].map { |r| r[:result] }] })
      .to eq([[16_364_001, [31]], [16_364_002, [123]]])
    expect(events.map { |e| whose(e) }).to eq(%i[ours ours])
  end

  it 'gives the shatter its damage and the cursed creature its roll' do
    rift([*our_cast, *reflections, prompt(100)])
    warded, hit = rift([our_shatter, *shards, prompt(103)])
    expect(warded[:hits]).to be_empty
    expect(hit[:target][:id]).to eq(16_364_002)
    expect(hit[:hits].map { |h| h[:damage] }).to eq([22])
    expect(hit[:resolutions].first).to include(type: :cs_td, bonus: 21, roll: 73, result: 120)
  end

  it "keeps the shatter apart from another spell cast in between" do
    rift([*our_cast, *reflections, prompt(100)])
    events = described_class.parse_events(["You hurl a ball of greenish-black flame at #{mutant}!", '   ... 40 points of damage!',
                                           our_shatter, *shards, prompt(103)], include_attack_events: true)
    expect(events.map { |e| [e[:name], e[:target][:id], e[:hits].sum { |h| h[:damage] }] })
      .to eq([[:balefire, 16_364_001, 40], [:glimpse_of_misfortune, 16_364_001, 0], [:glimpse_of_misfortune, 16_364_002, 22]])
  end

  it "keeps a nearby sorcerer's rift theirs, cast and shatter" do
    expect(rift([*their_cast, *reflections, prompt(100)]).map { |e| whose(e) }).to eq(%i[theirs theirs])
    expect(rift([their_shatter, *shards, prompt(103)]).map { |e| whose(e) }).to eq(%i[theirs theirs])
  end

  it "files shards with no opening line as nobody's" do
    expect(rift([*shards, prompt(103)]).map { |e| whose(e) }).to eq(%i[nobodys nobodys])
  end
end
