# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'gemstone/combat/parser'
require 'gemstone/combat/processor'

# Whose Volley a round is, remembered across chunks from the bow-raise
# (Processor::RUNNING_SPELL_SECONDS). A volley is four rounds on the whole
# room, about 4 seconds apart; only the bow-raise says whose it is. Lines are
# from GS4 XML logs, the players' names replaced.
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
  def volley(lines) = events(lines).map { |e| [e[:name], e[:target][:id], e[:hits].sum { |h| h[:damage] }, whose(e)] }

  def their_raise(name, id)
    %(Raising <a exist="#{id}" noun="#{name}">his</a> <a exist="584864003" noun="longbow">ruic longbow</a> high, ) +
      %(<a exist="#{id}" noun="#{name}">#{name}</a> looses arrow after arrow as fast as ) +
      %(<a exist="#{id}" noun="#{name}">he</a> can, filling the sky with a volley of deadly projectiles!)
  end

  let(:our_raise) do
    'Raising your <a exist="248203819" noun="longbow">ruic longbow</a> high, you loose arrow after arrow as fast as you can, ' \
      'filling the sky with a volley of deadly projectiles!'
  end
  let(:hail) { 'An ominous shadow falls over your surroundings as a whistling hail of arrows arcs down from above!' }
  let(:closing) { 'The air clears as the deadly volley of arrows abates.' }
  # A round: one arrow hits the mastodon, the next misses the skald.
  let(:round) do
    [hail,
     '[SMR result: 202 (Open d100: 58, Bonus: 58)]',
     "An arrow finds its mark!  #{bolded(585_400_977, 'mastodon', 'heavily armored battle mastodon', 'A')} is hit!",
     '   ... 10 points of damage!',
     '   Strike pierces upper arm!',
     'The arrow breaks into tiny fragments.',
     '[SMR result: 66 (Open d100: -26)]',
     "A falling arrow flashes past #{bolded(585_398_252, 'skald', 'grim gigas skald')} and shatters against the ground!"]
  end
  let(:hit_and_miss) { [[:volley, 585_400_977, 10], [:volley, 585_398_252, 0]] }

  it "files every round of a nearby archer's volley as theirs, the missed arrow included (real lines)" do
    first = volley([their_raise('Archer', -10_000_001), *round, prompt(100)])
    later = volley([*round, prompt(104)])
    last = volley([*round, closing, prompt(112)])
    expect([first, later, last]).to eq([hit_and_miss.map { |e| [*e, :theirs] }] * 3)
  end

  it 'keeps every round of our own volley ours (real lines)' do
    first = volley([our_raise, *round, prompt(100)])
    later = volley([*round, prompt(104)])
    last = volley([*round, closing, prompt(112)])
    expect([first, later, last]).to eq([hit_and_miss.map { |e| [*e, :ours] }] * 3)
  end

  it "files a round with no bow-raise on record as nobody's (walked into someone's volley)" do
    expect(volley([*round, prompt(100)])).to eq(hit_and_miss.map { |e| [*e, :nobodys] })
  end

  it 'ends the volley at the closing line' do
    volley([their_raise('Archer', -10_000_001), *round, closing, prompt(100)])
    expect(volley([*round, prompt(101)])).to eq(hit_and_miss.map { |e| [*e, :nobodys] })
  end

  it 'forgets a volley once its four rounds are over' do
    volley([our_raise, *round, prompt(100)])
    later = 100 + described_class::RUNNING_SPELL_SECONDS[:volley] + 1
    expect(volley([*round, prompt(later)])).to eq(hit_and_miss.map { |e| [*e, :nobodys] })
  end

  it 'keeps a last round 14 seconds after the bow-raise ours' do
    volley([our_raise, *round, prompt(100)])
    expect(volley([*round, prompt(114)])).to eq(hit_and_miss.map { |e| [*e, :ours] })
  end

  it 'forgets the volley when we move to another room' do
    volley(["<nav rm='7503309'/>", prompt(99)])
    volley([our_raise, *round, prompt(100)])
    expect(volley(["<nav rm='7503310'/>", *round, prompt(104)])).to eq(hit_and_miss.map { |e| [*e, :nobodys] })
  end

  it "ends only the older volley at the closing line when two archers' volleys overlap" do
    volley([their_raise('Archer', -10_000_001), *round, prompt(100)])
    volley([their_raise('Ranger', -10_000_002), *round, prompt(106)])
    volley([closing, prompt(112)])
    expect(volley([*round, prompt(114)])).to eq(hit_and_miss.map { |e| [*e, :theirs] })
  end

  it 'counts a round as ours while our volley and a nearby archer\'s both run' do
    volley([their_raise('Archer', -10_000_001), *round, prompt(100)])
    volley([our_raise, *round, prompt(102)])
    expect(volley([*round, prompt(104)])).to eq(hit_and_miss.map { |e| [*e, :ours] })
  end

  it "files a nearby archer's bow-raise round as theirs while our volley runs, and the next chunk's as ours" do
    volley([our_raise, *round, prompt(100)])
    expect(volley([their_raise('Archer', -10_000_001), *round, prompt(104)])).to eq(hit_and_miss.map { |e| [*e, :theirs] })
    expect(volley([*round, prompt(108)])).to eq(hit_and_miss.map { |e| [*e, :ours] })
  end

  it 'ends our volley at its closing line, not a nearby volley that has already run out' do
    volley([their_raise('Archer', -10_000_001), prompt(100)])
    volley([our_raise, prompt(117)])
    volley([closing, prompt(129)])
    expect(volley([*round, prompt(131)])).to eq(hit_and_miss.map { |e| [*e, :nobodys] })
  end

  it "keeps our volley ours past the closing line of a volley we walked in on" do
    volley(["<nav rm='7503309'/>", prompt(99)])
    expect(volley([*round, prompt(100)])).to eq(hit_and_miss.map { |e| [*e, :nobodys] })
    expect(volley([our_raise, *round, prompt(104)])).to eq(hit_and_miss.map { |e| [*e, :ours] })
    volley([closing, prompt(110)])
    expect(volley([*round, prompt(112)])).to eq(hit_and_miss.map { |e| [*e, :ours] })
  end

  it "keeps a walked-in volley nobody's round after round, and ends it at its closing line" do
    expect(volley([*round, prompt(100)])).to eq(hit_and_miss.map { |e| [*e, :nobodys] })
    expect(volley([*round, closing, prompt(104)])).to eq(hit_and_miss.map { |e| [*e, :nobodys] })
    expect(described_class.instance_variable_get(:@running_spells).keys).not_to include(%i[volley unseen])
  end

  it "keeps our new volley's first miss off the previous volley's event on the same creature" do
    mastodon = bolded(585_400_977, 'mastodon', 'heavily armored battle mastodon')
    volley([their_raise('Archer', -10_000_001), *round, prompt(100)])
    lines = [*round.first(4), closing, our_raise, hail,
             '[SMR result: 66 (Open d100: -26)]', "A falling arrow flashes past #{mastodon} and shatters against the ground!", prompt(112)]
    expect(volley(lines)).to eq([[:volley, 585_400_977, 10, :theirs], [:volley, 585_400_977, 0, :ours]])
  end
end
