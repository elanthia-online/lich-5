# frozen_string_literal: true

require_relative '../../spec_helper'

# Load spell data from fixture
load_spell_data

RSpec.describe Lich::Common::Spell do
  describe '#load_spell_data' do
    it 'does not reload the fixture once loaded' do
      expect(load_spell_data).to be true
      expect(described_class).not_to receive(:load)

      expect(load_spell_data).to be true
    end
  end

  describe '.load' do
    it 'loads spells from the fixture file' do
      expect(Lich::Common::Spell.list).not_to be_empty
    end

    it 'loads a reasonable number of spells' do
      # effect-list.xml contains 500+ spells
      expect(Lich::Common::Spell.list.size).to be > 400
    end
  end

  describe '.results_regex' do
    it 'is the union of lines cast waits on, plus any extra lines' do
      regex = Lich::Common::Spell.results_regex
      expect(regex).to match('Cast Roundtime 3 Seconds.')
      expect(regex).to match('Cast at what?')
      expect(regex).to match("But you don't have any mana!")
      expect(regex).to match('Your magic fizzles ineffectually.')
      expect(regex).to match('You do not currently have a target.')
      expect(regex).not_to match('You swing a broadsword at an orc!')

      extra = Lich::Common::Spell.results_regex(results_of_interest: /^Roundtime: \d+ sec\.$/)
      expect(extra).to match('Roundtime: 3 sec.')
      expect(extra).to match('Cast at what?')
    end
  end

  describe '#cast while engulfed by an ooze' do
    let(:refusal) { "You can't do that with all the ooze pressing in around you!" }
    let(:spell) { described_class[610].dup }
    let(:sent) { [] }

    before do
      script = Struct.new(:want_downstream, :want_downstream_xml).new(false, false)
      stub_const('Script', double(current: script, list: [script]))
      stub_const('Char', double(mana: 100, spirit: 10, stamina: 100, stance: 'offensive'))
      stub_const('Feat', double(known?: false))
      stub_const('Effects::Spells', double(active?: false))
      allow(spell).to receive_messages(
        mana_cost: 0, spirit_cost: 0, stamina_cost: 0, checkprep: 'None',
        waitrt?: nil, waitcastrt?: nil, sleep: nil, restore_stance_after_cast: nil
      )
      allow(spell).to receive(:dothistimeout) do |command, _timeout, pattern|
        sent << command
        raise 'cast kept retrying' if sent.size > 3

        refusal if refusal.match?(pattern)
      end
    end

    it 'returns the refusal after one prepare' do
      expect(spell.cast('#1')).to eq(refusal)
      expect(sent).to eq(['prepare 610'])
    end

    it 'returns the refusal to an incant' do
      expect(spell.force_incant).to eq(refusal)
      expect(sent).to eq(['incant 610'])
    end
  end

  describe '.[]' do
    context 'when looking up by number' do
      it 'finds Spirit Warding I by number 101' do
        spell = Lich::Common::Spell[101]
        expect(spell).not_to be_nil
        expect(spell.num).to eq(101)
        expect(spell.name).to eq('Spirit Warding I')
      end

      it 'finds a Major Elemental spell by number' do
        spell = Lich::Common::Spell[506]
        expect(spell).not_to be_nil
        expect(spell.num).to eq(506)
        expect(spell.name).to eq('Celerity')
      end

      it 'returns nil for unknown spell number' do
        spell = Lich::Common::Spell[99999]
        expect(spell).to be_nil
      end
    end

    context 'when looking up by name' do
      it 'finds Spirit Warding I by exact name' do
        spell = Lich::Common::Spell['Spirit Warding I']
        expect(spell).not_to be_nil
        expect(spell.num).to eq(101)
      end

      it 'finds spell by partial name match' do
        spell = Lich::Common::Spell['Spirit Warding']
        expect(spell).not_to be_nil
        expect(spell.name).to match(/Spirit Warding/)
      end

      it 'is case insensitive' do
        spell = Lich::Common::Spell['spirit warding i']
        expect(spell).not_to be_nil
        expect(spell.num).to eq(101)
      end
    end

    context 'when passed a Spell object' do
      it 'returns the same object' do
        spell = Lich::Common::Spell[101]
        expect(Lich::Common::Spell[spell]).to eq(spell)
      end
    end
  end

  describe 'spell properties' do
    let(:spirit_warding) { Lich::Common::Spell[101] }

    it 'has a number' do
      expect(spirit_warding.num).to eq(101)
    end

    it 'has a name' do
      expect(spirit_warding.name).to eq('Spirit Warding I')
    end

    it 'has a circle' do
      # Circle 1 for spell 101
      expect(spirit_warding.circle).to eq('1')
    end

    it 'has a type' do
      expect(spirit_warding.type).to eq('defense')
    end

    it 'has availability' do
      expect(spirit_warding.availability).to eq('all')
    end

    it 'has start message (msgup)' do
      expect(spirit_warding.msgup).to include('light blue glow surrounds you')
    end

    it 'has end message (msgdn)' do
      expect(spirit_warding.msgdn).to include('light blue glow leaves you')
    end

    it 'preserves verbatim whitespace in message regexes' do
      # msgup/msgdn are matched as regexes against the live game stream, which
      # puts two spaces after a sentence period. The XML loader must not collapse
      # that whitespace or the pattern stops matching (regression guard for the
      # REXML -> Ox conversion: Ox collapses whitespace unless told not to).
      expect(Lich::Common::Spell[215].msgup).to include(".  You feel charged with extra vitality")
    end
  end

  describe '#active?' do
    # Spells with a self-cast duration: outside the Lich runtime (no NilClass
    # extension) timeleft raises for a spell that has none.
    let(:spells) { Lich::Common::Spell.list.select { |s| s.instance_variable_get(:@duration)['self'] } }
    let(:clock) { [1_700_000_000.0] }

    # The spell list is shared by every spec; put each spell's tracking
    # state back afterwards.
    around do |example|
      saved = Lich::Common::Spell.list.map do |s|
        [s, %i[@active @timeleft @timestamp].map { |v| s.instance_variable_get(v) }]
      end
      begin
        example.run
      ensure
        saved.each do |s, values|
          %i[@active @timeleft @timestamp].zip(values) { |v, value| s.instance_variable_set(v, value) }
        end
      end
    end

    before do
      allow(Time).to receive(:now) { Time.at(clock[0]) }
      stub_const('Spellsong', Module.new { def self.timeleft = 5.0 })
      Lich::Common::Spell.list.each do |s|
        s.active = false
        s.timeleft = 0
      end
    end

    it 'answers false for a spell whose flag is off without reading timeleft' do
      spell = Lich::Common::Spell[101]
      spell.timeleft = 10.0
      expect(spell).not_to receive(:timeleft)
      expect(spell).not_to receive(:time_per_formula)

      expect(spell.active?).to be false
    end

    it 'leaves inactive spells unread when Spell.active scans the list' do
      spell = Lich::Common::Spell[101]
      spell.active = true
      spell.timeleft = 10.0
      others = Lich::Common::Spell.list.reject { |s| s.equal?(spell) }
      others.each { |s| expect(s).not_to receive(:timeleft) }

      expect(Lich::Common::Spell.active).to eq([spell])
    end

    it 'answers true while the flag is on and time remains' do
      spell = Lich::Common::Spell[101]
      spell.active = true
      spell.timeleft = 10.0
      clock[0] += 60

      expect(spell.active?).to be true
      expect(spell.timeleft).to be_within(1e-9).of(9.0)
    end

    it 'puts the spell down once its time has run out' do
      spell = Lich::Common::Spell[101]
      spell.active = true
      spell.timeleft = 1.0
      clock[0] += 120

      expect(spell.active?).to be false
      expect(Lich::Common::Spell.active).not_to include(spell)
      expect(spell.instance_variable_get(:@active)).to be false
    end

    # The answer before the flag check was added, as a reference.
    stock_active = ->(s) { (s.timeleft > 0) and s.instance_variable_get(:@active) }

    # One seeded random history of flag and timer changes on a fake clock,
    # recording every Spell.active list, active? answer and timeleft read.
    def spell_history(spells, clock, scan:, ask:)
      rng = Random.new(42)
      answers = []
      600.times do |step|
        clock[0] += rng.rand * 180
        spell = spells[rng.rand(spells.size)]
        case rng.rand(5)
        when 0 then spell.putdown
        when 1 then spell.timeleft = rng.rand * 30
        when 2 then spell.active = rng.rand < 0.5
        when 3
          spell.active = true
          spell.timeleft = rng.rand * 10
        end
        answers << [step, scan.call.map(&:num)] if (step % 3).zero?
        5.times do
          other = spells[rng.rand(spells.size)]
          answers << [step, other.num, ask.call(other) ? true : false, other.timeleft.round(9)]
        end
      end
      answers
    end

    it 'gives the same answers as reading timeleft first, over a random history' do
      start = clock[0]
      stock = spell_history(spells, clock,
                            scan: -> { spells.select { |s| stock_active.call(s) } },
                            ask: stock_active)

      clock[0] = start
      spells.each do |s|
        s.active = false
        s.timeleft = 0
      end
      fast = spell_history(spells, clock, scan: -> { Lich::Common::Spell.active }, ask: ->(s) { s.active? })

      expect(spells.size).to be > 100
      expect(stock.count { |row| row.size == 2 && !row[1].empty? }).to be > 50
      expect(fast).to eq(stock)
    end
  end

  describe '.list' do
    it 'returns all loaded spells' do
      list = Lich::Common::Spell.list
      expect(list).to be_an(Array)
      expect(list.first).to be_a(Lich::Common::Spell)
    end
  end

  describe '.upmsgs' do
    it 'returns spell start messages' do
      upmsgs = Lich::Common::Spell.upmsgs
      expect(upmsgs).to be_an(Array)
      expect(upmsgs.compact).not_to be_empty
    end
  end

  describe '.dnmsgs' do
    it 'returns spell end messages' do
      dnmsgs = Lich::Common::Spell.dnmsgs
      expect(dnmsgs).to be_an(Array)
      expect(dnmsgs.compact).not_to be_empty
    end
  end

  describe '#to_s' do
    it 'returns the spell name' do
      spell = Lich::Common::Spell[101]
      expect(spell.to_s).to eq('Spirit Warding I')
    end
  end

  describe '#circle_name' do
    before do
      # Mock Spells.get_circle_name
      stub_const('Spells', Module.new)
      allow(Spells).to receive(:get_circle_name).with('1').and_return('Minor Spirit')
    end

    it 'returns the circle name' do
      spell = Lich::Common::Spell[101]
      expect(spell.circle_name).to eq('Minor Spirit')
    end
  end

  describe 'spell circles' do
    it 'correctly identifies Minor Spirit spells (100s)' do
      spell = Lich::Common::Spell[107]
      expect(spell.circle).to eq('1')
    end

    it 'correctly identifies Major Spirit spells (200s)' do
      spell = Lich::Common::Spell[201]
      expect(spell).not_to be_nil
      expect(spell.circle).to eq('2')
    end

    it 'correctly identifies Cleric spells (300s)' do
      spell = Lich::Common::Spell[301]
      expect(spell).not_to be_nil
      expect(spell.circle).to eq('3')
    end

    it 'correctly identifies Minor Elemental spells (400s)' do
      spell = Lich::Common::Spell[401]
      expect(spell).not_to be_nil
      expect(spell.circle).to eq('4')
    end

    it 'correctly identifies Major Elemental spells (500s)' do
      spell = Lich::Common::Spell[501]
      expect(spell).not_to be_nil
      expect(spell.circle).to eq('5')
    end

    it 'correctly identifies Wizard spells (900s)' do
      spell = Lich::Common::Spell[901]
      expect(spell).not_to be_nil
      expect(spell.circle).to eq('9')
    end

    it 'correctly identifies Bard spells (1000s)' do
      spell = Lich::Common::Spell[1001]
      expect(spell).not_to be_nil
      expect(spell.circle).to eq('10')
    end
  end

  describe '#incant?' do
    it 'returns true for spells that can be incanted' do
      spell = Lich::Common::Spell[101]
      expect(spell.incant?).to be true
    end

    it 'returns false for spells marked no_incant' do
      # Find a spell with no_incant if one exists
      no_incant_spell = Lich::Common::Spell.list.find { |s| !s.incant? }
      if no_incant_spell
        expect(no_incant_spell.incant?).to be false
      end
    end
  end

  describe '#selfonly' do
    it 'returns false for spells available to all' do
      spell = Lich::Common::Spell[101] # Spirit Warding I is availability='all'
      expect(spell.selfonly).to be false
    end

    it 'returns true for self-only spells' do
      spell = Lich::Common::Spell[102] # Spirit Barrier is availability='self-cast'
      expect(spell.selfonly).to be true
    end
  end

  describe 'cost methods' do
    let(:spell) { Lich::Common::Spell[101] }

    it 'has mana cost' do
      # Spirit Warding I costs 1 mana
      expect(spell._cost).to include('mana')
      expect(spell._cost['mana']['self']).to eq('1')
    end
  end

  describe 'bonus methods' do
    let(:spell) { Lich::Common::Spell[101] }

    it 'has defense bonuses' do
      bonuses = spell._bonus
      expect(bonuses).to include('bolt-ds')
      expect(bonuses).to include('spirit-td')
    end
  end
end
