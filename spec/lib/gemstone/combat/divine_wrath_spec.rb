# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'gemstone/combat/parser'
require 'gemstone/combat/processor'

# Whose Divine Wrath (335) a round is, remembered across chunks
# (Processor::RUNNING_SPELL_SECONDS). The spell strikes the room at the cast
# and twice more, 6 seconds apart; the later rounds name no caster. Lines are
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

  def bolded(id, noun, name) = %(<pushBold/>a <a exist="#{id}" noun="#{noun}">#{name}</a><popBold/>)
  def prompt(t) = %(<prompt time="#{t}">&gt;</prompt>)
  def wrath(lines) = described_class.parse_events(lines, include_attack_events: true).select { |e| e[:name] == :divine_wrath }
  def whose(e) = e[:foreign_caster] ? :theirs : (e[:unowned] ? :nobodys : :ours)

  let(:warg) { bolded(602_343_962, 'warg', 'niveous giant warg') }
  let(:wargs) { %(<pushBold/>a <a exist="602343962" noun="warg">niveous giant warg's</a><popBold/>) }
  let(:golem) { bolded(602_318_244, 'golem', 'behemothic gorefrost golem') }
  let(:cleric) { '<a exist="-10000001" noun="Cleric">Cleric</a>' }
  let(:wizard) { '<a exist="-10000002" noun="Wizard">Wizard</a>' }
  let(:round) do
    ["A shadowy figure briefly materializes behind #{warg}, and a silent scream courses over #{wargs} visage.",
     '  CS: +485 - TD: +402 + CvA: +25 + d100: +53 == +161',
     '  Warding failed!',
     '   ... and hits for 32 points of damage!']
  end
  # A creature with no face shudders instead.
  let(:golem_round) do
    ["A shadowy figure briefly materializes behind #{golem}, and #{golem} silently shudders.",
     '  CS: +485 - TD: +402 + CvA: +25 + d100: +52 == +160',
     '  Warding failed!',
     '   ... and hits for 42 points of damage!']
  end
  let(:their_cast) do
    ["#{cleric} chants a reverent litany and clasps <a exist=\"-10000001\" noun=\"Cleric\">his</a> hands while tightly focusing <a exist=\"-10000001\" noun=\"Cleric\">his</a> thoughts...",
     "#{cleric} gestures at #{warg}."]
  end
  let(:their_closing) do
    "#{cleric}'s gaze refocuses again, and <a exist=\"-10000001\" noun=\"Cleric\">he</a> seems a bit less sure of <a exist=\"-10000001\" noun=\"Cleric\">himself</a>."
  end
  # A nearby wizard's own spell, warded off.
  let(:wizard_cast) do
    ["#{wizard} gestures at #{warg}.",
     "#{bolded(602_343_962, 'warg', 'niveous giant warg').sub('a <a', 'A <a')} is suddenly surrounded by a circle of flickering flames.",
     '  CS: +466 - TD: +426 + CvA: +25 + d100: +12 == +77',
     '  Warded off!',
     'The flickering flames slowly swirl around <pushBold/>the <a exist="602343962" noun="warg">warg</a><popBold/> once, then drift away.']
  end
  let(:our_cast) do
    ['You chant a reverent litany, clasping your hands while focusing upon the Divine Wrath spell...',
     "You gesture at #{warg}.",
     'As you pour your soul into an appeal to Arachne, you know that you are heard.  ' \
     'Your skin prickles sharply with a feeling as if a thousand spiders are crawling over its surface.']
  end

  it "keeps a nearby cleric's second and third rounds theirs (real lines)" do
    first = wrath([*their_cast, *round, prompt(100)])
    second = wrath([*round, prompt(106)])
    third = wrath([*round, their_closing, prompt(112)])
    expect([first, second, third].map { |r| r.map { |e| whose(e) } }).to eq([[:theirs], [:theirs], [:theirs]])
  end

  it 'keeps our own second and third rounds ours (real lines)' do
    first = wrath([*our_cast, *round, prompt(100)])
    second = wrath([*round, prompt(106)])
    third = wrath([*round, prompt(112)])
    expect([first, second, third].map { |r| r.map { |e| whose(e) } }).to eq([[:ours], [:ours], [:ours]])
  end

  it "files a round with no opening on record as nobody's (walked into someone's spell)" do
    expect(wrath([*round, prompt(100)]).map { |e| whose(e) }).to eq([:nobodys])
  end

  it "ends a nearby cleric's spell at the closing line" do
    wrath([*their_cast, *round, their_closing, prompt(100)])
    expect(wrath([*round, prompt(101)]).map { |e| whose(e) }).to eq([:nobodys])
  end

  it 'forgets a spell once its three rounds are over' do
    wrath([*their_cast, *round, prompt(100)])
    later = 100 + described_class::RUNNING_SPELL_SECONDS[:divine_wrath] + 1
    expect(wrath([*round, prompt(later)]).map { |e| whose(e) }).to eq([:nobodys])
  end

  it 'forgets the spell when we move to another room' do
    wrath(["<nav rm='13041131'/>", prompt(99)])
    wrath([*their_cast, *round, prompt(100)])
    expect(wrath(["<nav rm='13041132'/>", *round, prompt(106)]).map { |e| whose(e) }).to eq([:nobodys])
  end

  it "keeps our later round ours when a nearby wizard's cast shares its chunk (real lines)" do
    wrath([*our_cast, *round, prompt(100)])
    expect(wrath([*wizard_cast, *round, prompt(106)]).map { |e| whose(e) }).to eq([:ours])
  end

  it "files a nearby cleric's cast round as theirs while ours is running, every creature of it" do
    wrath([*our_cast, *round, prompt(100)])
    expect(wrath([*their_cast, *round, *golem_round, prompt(103)]).map { |e| whose(e) }).to eq(%i[theirs theirs])
  end

  # Our gesture ends its chunk with nothing resolved, so it is held over and
  # is the open event when the next chunk starts.
  let(:our_other_gesture) { ["You gesture at #{warg}.", 'Cast Roundtime 1 Second.'] }

  it "keeps a nearby cleric's later rounds theirs after a gesture of ours ends the chunk between them" do
    wrath([*their_cast, *round, prompt(100)])
    wrath([*our_other_gesture, prompt(105)])
    second = wrath([*round, prompt(106)])
    third = wrath([*round, prompt(112)])
    expect([second, third].map { |r| r.map { |e| whose(e) } }).to eq([[:theirs], [:theirs]])
  end

  it "files an unopened round as nobody's after a gesture of ours ends the chunk before it" do
    wrath([*our_other_gesture, prompt(105)])
    expect(wrath([*round, prompt(106)]).map { |e| whose(e) }).to eq([:nobodys])
  end

  it 'keeps our own spell ours when its gesture ends a chunk and its opening starts the next' do
    wrath([our_cast[0], our_cast[1], prompt(100)])
    first = wrath([our_cast[2], *round, prompt(100)])
    second = wrath([*round, prompt(106)])
    expect([first, second].map { |r| r.map { |e| whose(e) } }).to eq([[:ours], [:ours]])
  end

  it "does not open a spell for a nearby wizard whose cast shares an unopened round's chunk" do
    expect(wrath([*wizard_cast, *round, prompt(100)]).map { |e| whose(e) }).to eq([:nobodys])
    expect(wrath([*round, prompt(106)]).map { |e| whose(e) }).to eq([:nobodys])
  end

  it "keeps every creature of an unopened round nobody's, not only the first" do
    expect(wrath([*round, *golem_round, prompt(100)]).map { |e| whose(e) }).to eq(%i[nobodys nobodys])
  end

  it "gives each creature of a nearby cleric's later round its own event, a faceless one included (real lines)" do
    wrath([*their_cast, *round, prompt(100)])
    events = wrath([*round, *golem_round, prompt(106)])
    expect(events.map { |e| [e[:target][:id], e[:hits].map { |h| h[:damage] }, whose(e)] })
      .to eq([[602_343_962, [32], :theirs], [602_318_244, [42], :theirs]])
  end

  it 'recognizes a round that opens a chunk on a faceless creature (real lines)' do
    wrath([*our_cast, *round, prompt(100)])
    events = wrath([*golem_round, prompt(106)])
    expect(events.map { |e| [e[:target][:id], e[:hits].map { |h| h[:damage] }, whose(e)] }).to eq([[602_318_244, [42], :ours]])
  end
end
