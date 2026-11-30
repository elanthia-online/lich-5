# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'gemstone/combat/parser'
require 'gemstone/combat/processor'

# Whose Immolation (519) a flare-up is, remembered across chunks from the
# cast that set the creature burning (Processor::RUNNING_SPELL_SECONDS). The
# flames flare up 10 seconds after the cast and every 10 after that while
# they last; a flare-up names no caster. Lines are from GS4 logs, the
# players' names replaced.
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

  def bolded(id, noun, name, article = 'a') = %(<pushBold/>#{article} <a exist="#{id}" noun="#{noun}">#{name}</a><popBold/>)
  def prompt(t) = %(<prompt time="#{t}">&gt;</prompt>)
  def events(lines) = described_class.parse_events(lines, include_attack_events: true)
  def whose(e) = e[:foreign_caster] ? :theirs : (e[:unowned] ? :nobodys : :ours)
  def flares(lines) = events(lines).select { |e| e[:name] == :immolation }.map { |e| [e[:target][:id], e[:hits].sum { |h| h[:damage] }, whose(e)] }

  let(:golem) { bolded(43_596_732, 'golem', 'kelp-tangled coral golem') }
  let(:trenchling) { bolded(43_596_726, 'trenchling', 'scaly needle-toothed trenchling') }
  let(:wizard) { '<a exist="-10000001" noun="Wizard">Wizard</a>' }

  def burst(creature, pronoun, id, noun, damage)
    ['  CS: +556 - TD: +465 + CvA: +25 + d100: +75 == +191',
     '  Warding failed!',
     "Wisps of black smoke swirl around #{creature} and <pushBold/><a exist=\"#{id}\" noun=\"#{noun}\">#{pronoun}</a><popBold/> " \
     "bursts into flame causing #{damage} points of damage!",
     '   ... 40 points of damage!',
     '   Left arm burnt away at elbow.  Ointment won\'t help.',
     "The flames around #{creature} continue to burn!"]
  end

  let(:our_cast) { ["You gesture at #{golem}.", *burst(golem, 'it', 43_596_732, 'golem', 34), 'Cast Roundtime 3 Seconds.'] }
  let(:their_cast) { ["#{wizard} gestures at #{golem}.", *burst(golem, 'it', 43_596_732, 'golem', 34)] }
  let(:flare_up) do
    ["The flames surrounding #{golem} flare up violently...",
     '   ... 15 points of damage!',
     '   Burst of flames to back fries shoulder blades.  Youch!',
     "The flames around #{golem} continue to burn!"]
  end
  let(:die_down) { "The flames surrounding #{golem} quickly die down." }

  it 'makes a flare-up 10 seconds after our cast ours, bound to the creature (real lines)' do
    events([*our_cast, prompt(100)])
    expect(flares([*flare_up, prompt(110)])).to eq([[43_596_732, 15, :ours]])
  end

  it "makes a flare-up after a nearby player's cast theirs (real lines)" do
    events([*their_cast, prompt(100)])
    expect(flares([*flare_up, prompt(110)])).to eq([[43_596_732, 15, :theirs]])
  end

  it "files a flare-up on a creature nobody was seen to set burning as nobody's" do
    expect(flares([*flare_up, prompt(100)])).to eq([[43_596_732, 15, :nobodys]])
  end

  it 'keeps every flare-up ours while the flames keep flaring, a minute after the cast' do
    events([*our_cast, prompt(100)])
    later = [110, 120, 130, 140, 150, 160].map { |t| flares([*flare_up, prompt(t)]) }
    expect(later).to eq([[[43_596_732, 15, :ours]]] * 6)
  end

  it 'forgets the flames once they stop flaring' do
    events([*our_cast, prompt(100)])
    later = 100 + described_class::RUNNING_SPELL_SECONDS[:immolation] + 1
    expect(flares([*flare_up, prompt(later)])).to eq([[43_596_732, 15, :nobodys]])
  end

  it 'forgets the flames when they die down' do
    events([*our_cast, prompt(100)])
    events([die_down, prompt(105)])
    expect(flares([*flare_up, prompt(110)])).to eq([[43_596_732, 15, :nobodys]])
  end

  it 'keeps our flare-up ours when a nearby player sets another creature burning in its chunk' do
    events([*our_cast, prompt(100)])
    other = ["#{wizard} gestures at #{trenchling}.", *burst(trenchling, 'she', 43_596_726, 'trenchling', 76)]
    expect(flares([*other, *flare_up, prompt(110)])).to eq([[43_596_732, 15, :ours]])
  end
end
