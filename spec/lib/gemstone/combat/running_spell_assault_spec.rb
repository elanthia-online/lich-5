# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'gemstone/combat/parser'
require 'gemstone/combat/processor'

# A running spell's round (Definitions::Attacks::RUNNING_SPELL_ROUNDS) landing
# between an assault's opener and its next targetless round is a late strike
# of an earlier cast, not a new attack of ours: the assault keeps its target.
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
    stub_const('Lich::Gemstone::Combat::Creature', Class.new do
      define_singleton_method(:in_room) { |*_filters| [] }
      define_singleton_method(:[]) { |_id| nil }
    end)
    %i[@death_watch @death_announced @held_cast @held_pre_flares @deferred_emits @running_spells @spell_victims_dead
       @running_room @active_assault].each { |iv| described_class.instance_variable_set(iv, nil) }
  end

  def prompt(t) = %(<prompt time="#{t}">&gt;</prompt>)
  def events(lines) = described_class.parse_events(lines, include_attack_events: true)

  let(:combatant) { '<pushBold/>the <a exist="11755131" noun="combatant">triton combatant</a><popBold/>' }
  let(:myrmidon) { '<pushBold/>a <a exist="31721305" noun="myrmidon">chitinous kiramon myrmidon</a><popBold/>' }
  let(:opener) { "You rotate your wrist, your slim short sword executing a casual spin to establish your flow as you advance upon #{combatant}!" }
  let(:reverse) do
    ['Flowing with deadly grace, you smoothly reverse the direction of your blade and slash again!',
     '  AS: +618 vs DS: +172 with AvD: -15 + d100 roll: +11 = +442', '   ... and hit for 44 points of damage!']
  end

  {
    meteor_swarm: ['Blazing meteorite fragments crash down onto <pushBold/>a <a exist="31721305" noun="myrmidon">chitinous kiramon myrmidon</a><popBold/>, dealing 43 damage!',
                   '   ... 20 points of damage!'],
    sandstorm: ['The sandstorm scours a chitinous kiramon myrmidon with a blast of sand!', '   ... 35 points of damage!'],
    earthen_fury: ['Craggy debris explodes from the ground beneath a chitinous kiramon myrmidon!', '   ... 35 points of damage!'],
    divine_wrath: ['A shadowy figure briefly materializes behind <pushBold/>a <a exist="31721305" noun="myrmidon">chitinous kiramon myrmidon</a><popBold/>, ' \
                   'and a silent scream courses over <pushBold/>a <a exist="31721305" noun="myrmidon">chitinous kiramon myrmidon\'s</a><popBold/> visage.',
                   '  CS: +485 - TD: +402 + CvA: +25 + d100: +53 == +161', '  Warding failed!', '   ... and hits for 32 points of damage!'],
    volley: ['An ominous shadow falls over your surroundings as a whistling hail of arrows arcs down from above!',
             '[SMR result: 199 (Open d100: 48, Bonus: 60)]',
             '<pushBold/>A <a exist="31721305" noun="myrmidon">chitinous kiramon myrmidon</a><popBold/> is transfixed by an arrow\'s descent!',
             '   ... 15 points of damage!'],
    immolation: ['The flames surrounding <pushBold/>a <a exist="31721305" noun="myrmidon">chitinous kiramon myrmidon</a><popBold/> flare up violently...',
                 '   ... 15 points of damage!'],
    tangleweed: ['[SMR result: 306 (Open d100: 169, Bonus: 38)]',
                 'The <a exist="33754347" noun="vine">thorny vine</a> lashes out violently at <pushBold/>a <a exist="31721305" noun="myrmidon">chitinous kiramon myrmidon</a><popBold/>, ' \
                 'dragging <pushBold/><a exist="31721305" noun="myrmidon">it</a><popBold/> to the ground!',
                 '   ... 25 points of damage!']
  }.each do |spell, round|
    it "keeps Flurry's target across a #{spell} round between its opener and its reverse" do
      events([opener, prompt(100)])
      events([*round, prompt(101)])
      flurry = events([*reverse, prompt(102)]).find { |e| e[:name] == :flurry }
      expect([flurry[:target][:id], flurry[:hits].map { |h| h[:damage] }]).to eq([11_755_131, [44]])
    end
  end

  it "keeps Flurry's target when an Immolation flare-up shares the reverse round's chunk" do
    events([opener, prompt(100)])
    flare_up = ['The flames surrounding <pushBold/>a <a exist="31721305" noun="myrmidon">chitinous kiramon myrmidon</a><popBold/> flare up violently...',
                '   ... 15 points of damage!']
    flurry = events([*flare_up, *reverse, prompt(102)]).find { |e| e[:name] == :flurry }
    expect([flurry[:target][:id], flurry[:hits].map { |h| h[:damage] }]).to eq([11_755_131, [44]])
  end

  let(:other_reverse) do
    actor = '<a exist="-12345" noun="Ally">Ally</a>'
    ["Flowing with deadly grace, #{actor} smoothly reverses the direction of his blade and slashes again!",
     '  AS: +618 vs DS: +172 with AvD: -15 + d100 roll: +11 = +442', '   ... and hits for 77 points of damage!']
  end

  it "keeps another player's targetless Flurry separate from our next reverse" do
    events([opener, prompt(100)])
    other = events([*other_reverse, prompt(101)]).find { |e| e[:name] == :flurry }
    expect(other[:attacker][:id]).to eq(-12_345)
    expect(other[:foreign_caster]).to be(true)
    expect(other[:target]).to eq({})
    expect(other[:hits].map { |h| h[:damage] }).to eq([77])

    ours = events([*reverse, prompt(102)]).find { |e| e[:name] == :flurry }
    expect(ours[:target][:id]).to eq(11_755_131)
    expect(ours[:hits].map { |h| h[:damage] }).to eq([44])
  end

  it "credits our reverse to us when it follows another player's in the same chunk" do
    other, ours = events([opener, *other_reverse, *reverse, prompt(100)]).select { |e| e[:name] == :flurry }
    expect(ours[:foreign_caster]).to be_falsey
    expect(ours[:target][:id]).to eq(11_755_131)
    expect(ours[:hits].map { |h| h[:damage] }).to eq([44])
    expect(other[:target]).to eq({})
    expect(other[:hits].map { |h| h[:damage] }).to eq([77])
  end

  it "keeps another player's barrage out of our open barrage" do
    ally = '<a exist="-12345" noun="Ally">Ally</a>'
    his = '<a exist="-12345" noun="Ally">his</a>'
    quiver = '<a exist="229759970" noun="quiver">quiver</a>'
    events(["Drawing several arrows from your #{quiver}, you grip them loosely between your fingers in preparation for a rapid barrage.", prompt(100)])
    theirs = events(["Drawing several arrows from #{his} #{quiver}, #{ally} grips them loosely between #{his} fingers in preparation for a rapid barrage.",
                     "Nocking another arrow to #{his} bowstring, #{ally} swiftly draws back and looses again!",
                     "#{combatant.capitalize}'s aura absorbs some of the damage!", '   ... 77 points of damage!', prompt(101)])
             .select { |e| e[:name] == :barrage }
    expect(theirs.map { |e| [e[:attacker][:id], e[:foreign_caster], e[:target]] }).to eq([[-12_345, true, {}], [-12_345, true, {}]])
    # our bracket is still open, and their strike did not become its target
    expect(described_class.instance_variable_get(:@active_assault)).to include(name: :barrage, target: nil)

    ours = events(['Nocking another arrow to your bowstring, you swiftly draw back and loose again!',
                   '  AS: +618 vs DS: +172 with AvD: -15 + d100 roll: +11 = +442', '   ... and hit for 44 points of damage!', prompt(102)])
           .find { |e| e[:name] == :barrage }
    expect(ours[:foreign_caster]).to be_falsey
    expect(ours[:hits].map { |h| h[:damage] }).to eq([44])
  end

  it 'still drops the bracket for a new attack of ours' do
    events([opener, prompt(100)])
    events(["You thrust with a slim short sword at #{myrmidon}!", '  AS: +618 vs DS: +172 with AvD: -15 + d100 roll: +11 = +442', prompt(101)])
    expect(described_class.instance_variable_get(:@active_assault)).to be_nil
  end
end
