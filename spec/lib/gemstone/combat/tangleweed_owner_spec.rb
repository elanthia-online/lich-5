# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'gemstone/combat/parser'
require 'gemstone/combat/processor'

# Whose Tangleweed (610) a lash is. The vine sprouts a chunk or more after
# its cast, lashes every 8 seconds for minutes, and no line of it but the
# one that feeds its owner says whose it is; its name is the caster's own
# choice. Lines are from GS4 logs, the players' names replaced.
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
  def lashes(lines) = events(lines).select { |e| e[:name] == :tangleweed }.map { |e| [e[:target][:id], e[:hits].sum { |h| h[:damage] }, whose(e)] }

  let(:berserker) { bolded(248_660_560, 'berserker', 'tattooed gigas berserker') }
  let(:her) { '<pushBold/><a exist="248660560" noun="berserker">her</a><popBold/>' }
  let(:ranger) { '<a exist="-10000001" noun="Ranger">Ranger</a>' }
  let(:wizard) { '<a exist="-10000002" noun="Wizard">Wizard</a>' }

  def sprout(id, noun = 'briar', name = 'violently lashing emerald briar')
    %(A <a exist="#{id}" noun="#{noun}">#{name}</a> bestrewn with unnaturally sharp spikes suddenly sprouts from the ground and begins to thrash about violently!)
  end

  def lash(id, noun = 'briar', name = 'lashing emerald briar')
    ['[SMR result: 306 (Open d100: 169, Bonus: 38)]',
     %(The <a exist="#{id}" noun="#{noun}">#{name}</a> lashes out violently at #{berserker}, dragging #{her} to the ground!),
     '   ... 25 points of damage!',
     '   Solid leg grapple, pulls muscles to their limits!']
  end

  let(:our_prepare) { "<spell exist='spell'>Tangleweed</spell>A haze of black mist gathers around you as you prepare Tangleweed..." }
  let(:feeds_us) { 'A runner from your <a exist="248666702" noun="briar">briar</a> brushes against you and you feel strengthened by the contact.' }
  let(:feeds_them) do
    'A <a exist="248666702" noun="briar">briar</a> runner brushes against <a exist="-10000001" noun="Ranger">Ranger</a> ' \
      'and <a exist="-10000001" noun="Ranger">he</a> appears strengthened by the contact.'
  end
  let(:their_gesture) { "#{ranger} gestures at #{berserker}." }
  let(:hit) { [[248_660_560, 25]] }

  # An evoked cast prints no gesture: preparation, roundtime, then the sprout.
  def our_cast(at)
    events([our_prepare, 'Your spell is ready.', prompt(at)])
    events(['Cast Roundtime 1 Second.', prompt(at)])
  end

  it 'makes the vine that sprouts after our own cast ours, and its lashes minutes later (real lines)' do
    our_cast(100)
    first = lashes([sprout(248_666_702), *lash(248_666_702), prompt(101)])
    later = lashes([*lash(248_666_702), prompt(245)])
    expect([first, later]).to eq([hit.map { |e| [*e, :ours] }] * 2)
  end

  # The spell's tag opens every preparation line, so the words after it do
  # not matter: the standard ones (PREP PHRASES OFF), and a message of the
  # player's own that never names the spell (these words are made up).
  ["<spell exist='spell'>Tangleweed</spell>You gesture while calling upon the lesser spirits to aid you with the Tangleweed spell...",
   "<spell exist='spell'>Tangleweed</spell>You murmur to the roots beneath your feet, coaxing them toward the surface..."].each do |prepare|
    it "makes the vine ours whatever our preparation's words: #{prepare[39, 30]}..." do
      events([prepare, 'Your spell is ready.', prompt(100)])
      events(['Cast Roundtime 1 Second.', prompt(100)])
      expect(lashes([sprout(248_666_702), *lash(248_666_702), prompt(101)])).to eq(hit.map { |e| [*e, :ours] })
    end
  end

  it 'does not take a line that only says the words for a preparation of ours' do
    events(['A haze of black mist gathers around Ranger as you prepare Tangleweed...', prompt(100)])
    events(['Cast Roundtime 1 Second.', prompt(100)])
    expect(lashes([sprout(248_666_702), *lash(248_666_702), prompt(101)])).to eq(hit.map { |e| [*e, :nobodys] })
  end

  it 'keeps our preparation when we move before casting it' do
    events(["<nav rm='7503309'/>", prompt(99)])
    events([our_prepare, 'Your spell is ready.', prompt(100)])
    events(["<nav rm='7503310'/>", prompt(102)])
    events(['Cast Roundtime 1 Second.', prompt(103)])
    expect(lashes([sprout(248_666_702), *lash(248_666_702), prompt(104)])).to eq(hit.map { |e| [*e, :ours] })
  end

  it 'still knows the sprout is ours when other chunks come between the cast and it' do
    our_cast(100)
    events(["#{wizard} brings a hand up to <a exist=\"-10000002\" noun=\"Wizard\">his</a> lips and forms a sign.", prompt(100)])
    events(['You feel more refreshed.', prompt(101)])
    expect(lashes([sprout(248_666_702), *lash(248_666_702), prompt(101)])).to eq(hit.map { |e| [*e, :ours] })
  end

  it "makes the vine that sprouts after a nearby player's bare gesture theirs (real lines)" do
    events([their_gesture, prompt(100)])
    first = lashes([sprout(248_666_702), *lash(248_666_702), prompt(100)])
    later = lashes([*lash(248_666_702), prompt(108)])
    expect([first, later]).to eq([hit.map { |e| [*e, :theirs] }] * 2)
  end

  it "does not take a gesture that carried its own spell for the vine's cast" do
    warded = ["#{wizard} gestures at #{berserker}.",
              "#{bolded(248_660_560, 'berserker', 'tattooed gigas berserker', 'A')} is suddenly surrounded by a circle of flickering flames.",
              '  CS: +466 - TD: +426 + CvA: +25 + d100: +12 == +77', '  Warded off!']
    events([*warded, prompt(100)])
    expect(lashes([sprout(248_666_702), *lash(248_666_702), prompt(100)])).to eq(hit.map { |e| [*e, :nobodys] })
  end

  it 'does not make a sprout ours after a cast of some other spell' do
    events(["<spell exist='spell'>Camouflage</spell>A haze of black mist gathers around you as you prepare Camouflage...", prompt(100)])
    events(['Cast Roundtime 3 Seconds.', prompt(100)])
    expect(lashes([sprout(248_666_702), *lash(248_666_702), prompt(101)])).to eq(hit.map { |e| [*e, :nobodys] })
  end

  # An incanted spell's preparation carries no spell tag; the game opens it
  # with its cast time (real lines from a GS4 log, 2026-11-30).
  let(:our_incant) do
    "<indicator id='IconHIDDEN' visible='n'/><castTime value='1796022608'/>A haze of black mist gathers around you as you prepare Tangleweed..."
  end

  it 'makes the vine that sprouts after our incanted Tangleweed ours' do
    events([our_incant, 'Cast Roundtime 1 Second.', prompt(100)])
    expect(lashes([sprout(248_666_702), *lash(248_666_702), prompt(101)])).to eq(hit.map { |e| [*e, :ours] })
  end

  it "keeps an evoked cast ours when the cast chunk's first line carries its cast time (real lines)" do
    events([our_prepare, 'Your spell is ready.', prompt(100)])
    events(["<spell>None</spell><castTime value='1796022608'/>You come out of hiding.", 'Cast Roundtime 1 Second.', prompt(100)])
    expect(lashes([sprout(248_666_702), *lash(248_666_702), prompt(101)])).to eq(hit.map { |e| [*e, :ours] })
  end

  it 'lets a released preparation cover no later cast' do
    events([our_prepare, 'Your spell is ready.', prompt(100)])
    events(['You feel the magic of your spell rush away from you.', prompt(102)])
    events(["<castTime value='1796022700'/>A haze of black mist gathers around you as you prepare Call Swarm...", 'Cast Roundtime 3 Seconds.', prompt(104)])
    expect(lashes([sprout(248_666_702), *lash(248_666_702), prompt(105)])).to eq(hit.map { |e| [*e, :nobodys] })
  end

  it 'lets a preparation past its window cover no cast' do
    events([our_prepare, 'Your spell is ready.', prompt(100)])
    later = 100 + described_class::RUNNING_SPELL_SECONDS[:tangleweed_prep] + 1
    events(['Cast Roundtime 1 Second.', prompt(later)])
    expect(lashes([sprout(248_666_702), *lash(248_666_702), prompt(later + 1)])).to eq(hit.map { |e| [*e, :nobodys] })
  end

  it 'lets one preparation cover one cast' do
    our_cast(100)
    events([sprout(248_666_702), *lash(248_666_702), prompt(101)])
    events(['Cast Roundtime 3 Seconds.', prompt(110)])
    expect(lashes([sprout(248_700_000), *lash(248_700_000), prompt(111)])).to eq(hit.map { |e| [*e, :nobodys] })
  end

  # A lash that topples a mount pins its rider (one hit), then the lash's
  # own hit on the mount prints (real lines, processor_inbound_spec's
  # mount-collapse fixture, with the vine linked).
  def toppling_lash(id)
    masto = bolded(130_483_104, 'mastodon', 'heavily armored battle mastodon')
    maiden = bolded(130_483_100, 'shield-maiden', 'brawny gigas shield-maiden')
    ['[SMR result: 125 (Open d100: 12, Bonus: 9)]',
     %(The <a exist="#{id}" noun="briar">lashing emerald briar</a> lashes out violently at #{masto}, dragging it to the ground!),
     "#{maiden} is pinned beneath #{masto} as it falls!", '   ... 5 points of damage!',
     "   Blow raises a welt on #{bolded(130_483_100, 'shield-maiden', "gigas shield-maiden's", 'the')} left arm.",
     '   ... 5 points of damage!', '   Attempt to grab from behind shrugged off.']
  end

  def split(lines) = events(lines).select { |e| %i[tangleweed mount_collapse].include?(e[:name]) }
                                  .map { |e| [e[:name], e[:target][:id], e[:hits].sum { |h| h[:damage] }, whose(e)] }

  it "splits a nearby player's lash that topples a mount between the mount and the pinned rider, both theirs" do
    events([their_gesture, prompt(100)])
    expect(split([sprout(248_666_702), *toppling_lash(248_666_702), prompt(100)]))
      .to contain_exactly([:tangleweed, 130_483_104, 5, :theirs], [:mount_collapse, 130_483_100, 5, :theirs])
  end

  it 'keeps the split for our own vine, both ours' do
    our_cast(100)
    expect(split([sprout(248_666_702), *toppling_lash(248_666_702), prompt(101)]))
      .to contain_exactly([:tangleweed, 130_483_104, 5, :ours], [:mount_collapse, 130_483_100, 5, :ours])
  end

  it "files the pinned rider as nobody's when the vine is, and as theirs once the vine feeds them in that chunk" do
    expect(split([*toppling_lash(248_666_702), prompt(100)]))
      .to contain_exactly([:tangleweed, 130_483_104, 5, :nobodys], [:mount_collapse, 130_483_100, 5, :nobodys])
    expect(split([*toppling_lash(248_666_702), feeds_them, prompt(108)]))
      .to contain_exactly([:tangleweed, 130_483_104, 5, :theirs], [:mount_collapse, 130_483_100, 5, :theirs])
  end

  # The tracker's default: attack events off, so an event with no hits yet
  # is dropped at a target switch rather than saved.
  def split_default(lines)
    described_class.parse_events(lines, include_attack_events: false)
                   .select { |e| %i[tangleweed mount_collapse].include?(e[:name]) }
                   .map { |e| [e[:name], e[:target][:id], e[:hits].sum { |h| h[:damage] }, whose(e)] }
  end

  it 'splits our own toppling lash between mount and rider with attack events off' do
    our_cast(100)
    events([sprout(248_666_702), prompt(100)])
    expect(split_default([*toppling_lash(248_666_702), prompt(108)]))
      .to contain_exactly([:tangleweed, 130_483_104, 5, :ours], [:mount_collapse, 130_483_100, 5, :ours])
  end

  it "keeps our toppling lash ours after a nearby player's lash in the same chunk, with attack events off" do
    events([their_gesture, prompt(99)])
    events([sprout(248_600_001), prompt(99)])
    our_cast(100)
    events([sprout(248_666_702), prompt(100)])
    expect(split_default([*lash(248_600_001), *toppling_lash(248_666_702), prompt(108)]))
      .to contain_exactly([:tangleweed, 248_660_560, 25, :theirs], [:tangleweed, 130_483_104, 5, :ours],
                          [:mount_collapse, 130_483_100, 5, :ours])
  end

  it "files a lash from a vine never seen sprouting as nobody's" do
    expect(lashes([*lash(248_666_702), prompt(100)])).to eq(hit.map { |e| [*e, :nobodys] })
  end

  it 'makes a vine ours once it feeds us, that lash included (real lines)' do
    first = lashes([*lash(248_666_702), feeds_us, prompt(100)])
    later = lashes([*lash(248_666_702), prompt(108)])
    expect([first, later]).to eq([hit.map { |e| [*e, :ours] }] * 2)
  end

  it "makes a vine a nearby player's once it feeds them, whatever the sprout said (real lines)" do
    events(["#{wizard} gestures at #{berserker}.", prompt(100)])
    events([sprout(248_666_702), *lash(248_666_702), prompt(100)])
    fed = lashes([*lash(248_666_702), feeds_them, prompt(108)])
    expect(fed).to eq(hit.map { |e| [*e, :theirs] })
    expect(described_class.instance_variable_get(:@running_spells)[[:tangleweed, '248666702']][:owner]).to eq('Ranger')
  end

  it 'tells two vines of the same name apart by their ids' do
    our_cast(100)
    events([sprout(248_666_702), *lash(248_666_702), prompt(101)])
    events([their_gesture, prompt(102)])
    events([sprout(248_700_000), *lash(248_700_000), prompt(102)])
    expect(lashes([*lash(248_666_702), *lash(248_700_000), prompt(110)]))
      .to eq([[248_660_560, 25, :ours], [248_660_560, 25, :theirs]])
  end

  it "knows a vine by its id whatever the caster named it" do
    our_cast(100)
    events([sprout(248_666_702, 'tendrils', 'some delicate green tendrils covered with tiny barbed hooks'), prompt(101)])
    expect(lashes([*lash(248_666_702, 'tendrils', 'delicate green tendrils'), prompt(109)])).to eq(hit.map { |e| [*e, :ours] })
  end

  it 'keeps the vine ours when its creature dies and it turns on another (real lines)' do
    warg = bolded(602_168_446, 'warg', 'niveous giant warg')
    our_cast(100)
    events([sprout(248_666_702), *lash(248_666_702), prompt(101)])
    events(["#{bolded(248_660_560, 'berserker', 'tattooed gigas berserker', 'A')} rolls over onto " + "#{her} side with a whimper before surrendering to death.", prompt(105)])
    next_lash = ['[SMR result: 219 (Open d100: 92, Bonus: 37)]',
                 "The <a exist=\"248666702\" noun=\"briar\">lashing emerald briar</a> lashes out violently at #{warg}, " + 'dragging <pushBold/><a exist="602168446" noun="warg">it</a><popBold/> to the ground!',
                 '   ... 20 points of damage!']
    expect(lashes([*next_lash, prompt(109)])).to eq([[602_168_446, 20, :ours]])
  end

  it 'forgets the vine when it dissolves' do
    our_cast(100)
    events([sprout(248_666_702), *lash(248_666_702), prompt(101)])
    events(['The <a exist="248666702" noun="briar">lashing emerald briar</a> suddenly stops moving, drops to the ground, and dissolves away.', prompt(150)])
    expect(lashes([*lash(248_666_702), prompt(151)])).to eq(hit.map { |e| [*e, :nobodys] })
  end

  it 'keeps our vine ours across a move out of its room and back' do
    events(["<nav rm='7503309'/>", prompt(99)])
    our_cast(100)
    events([sprout(248_666_702), *lash(248_666_702), prompt(101)])
    events(["<nav rm='7503310'/>", prompt(105)])
    expect(lashes(["<nav rm='7503309'/>", *lash(248_666_702), prompt(117)])).to eq(hit.map { |e| [*e, :ours] })
  end
end
