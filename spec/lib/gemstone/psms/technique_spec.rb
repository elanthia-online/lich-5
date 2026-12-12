# frozen_string_literal: true

require_relative 'psm_spec_helper'

# Shared technique behaviour every PSM category gets from PSMS::Technique.
RSpec.describe Lich::Gemstone::PSMS::Technique do
  include_context 'psm game state'

  let(:cman) { Lich::Gemstone::CMan }
  let(:weapon) { Lich::Gemstone::Weapon }
  let(:warcry) { Lich::Gemstone::Warcry }

  before do
    ranks('cman.burst' => 1, 'cman.surge' => 1, 'cman.bullrush' => 1, 'cman.coupdegrace' => 2,
          'weapon.thrash' => 1)
  end

  describe 'cooldowns' do
    it 'finds a cooldown by the long name when asked by the short one' do
      effects('Cooldowns', 'Bull Rush')
      expect(cman.available?('bullrush')).to be(false)
    end

    it 'honors ignore_cooldown for techniques that allow it' do
      effects('Cooldowns', 'Burst of Swiftness')
      expect(cman.available?('burst')).to be(false)
      expect(cman.available?('burst', ignore_cooldown: true)).to be(true)
    end

    it 'does not ignore the cooldown of techniques that do not allow it' do
      effects('Cooldowns', 'Bull Rush')
      expect(cman.available?('bullrush', ignore_cooldown: true)).to be(false)
    end

    it 'is unavailable while overexerted' do
      effects('Debuffs', 'Overexerted')
      expect(cman.available?('bullrush')).to be(false)
    end
  end

  describe '.free_under' do
    it 'raises on the first check under the buff when an only: name is not a technique in the category' do
      category = Module.new do
        extend Lich::Gemstone::PSMS::Technique
        techniques({ 'test_strike' => { short_name: 'teststrike', type: :attack, cost: { stamina: 10 } } },
                   type: 'TestCategory', verb: 'test')
        free_under 'Shadow Dance', only: 'silent_strike', affects: :cost
      end
      expect(category.affordable?('teststrike')).to be(true) # buff down: the only: list is never read
      effects('Buffs', 'Shadow Dance')
      expect { category.affordable?('teststrike') }.to raise_error(ArgumentError)
    end
  end

  describe '.cost' do
    it 'prices a technique at its cooldown cost while its cooldown is active' do
      expect(cman.cost('burst')).to eq(stamina: 30)
      effects('Cooldowns', 'Burst of Swiftness')
      expect(cman.cost('surge')).to eq(stamina: 30)
      expect(cman.cost('burst')).to eq(stamina: 60)
    end

    it 'prices a warcry at its single target cost when aimed at one target' do
      expect(warcry.cost('bellow')).to eq(stamina: 20)
      expect(warcry.cost('bellow', target: 'all')).to eq(stamina: 20)
      expect(warcry.cost('bellow', target: orc)).to eq(stamina: 10)
      expect(warcry.cost('growl', target: 12_345)).to eq(stamina: 7)
      expect(warcry.cost('holler', target: orc)).to eq(stamina: 20)
    end

    it 'checks affordability against the current cost' do
      XMLData.stamina = 45
      expect(cman.affordable?('burst')).to be(true)
      effects('Cooldowns', 'Burst of Swiftness')
      expect(cman.affordable?('burst')).to be(false)
      expect(Lich::Gemstone::PSMS.assess('burst', 'CMan', true)).to be(false)
    end
  end

  describe '.buff_active?' do
    it 'reads a CMan buff, by name or pattern' do
      expect(cman.buff_active?('burst')).to be(false)
      effects('Buffs', 'Enh. Dexterity (+10)', 'Empowered (+20)')
      expect(cman.buff_active?('burst')).to be(true)
      expect(cman.buff_active?('coup_de_grace')).to be(true)
      expect(cman.buff_active?('bullrush')).to be(false)
    end

    it 'reads the thrash buff' do
      effects('Buffs', 'Forceful Blows')
      expect(weapon.buff_active?('thrash')).to be(true)
    end

    it 'ignores an expired buff' do
      XMLData.save_dialogs('Buffs', { 'Forceful Blows' => Time.now.to_f - 1 })
      expect(weapon.buff_active?('thrash')).to be(false)
    end
  end

  describe 'commands' do
    it 'sends a warcry by its short name whatever name it was asked by' do
      expect(warcry.command("Seanette's Shout")).to eq('warcry shout')
      expect(warcry.command('carns_cry', orc)).to eq('warcry cry #12345')
    end

    it 'treats every assault, including thrash and guardant thrusts, as an assault' do
      %w[barrage flurry fury gthrusts pummel thrash].each { |name| expect(weapon.assault?(name)).to be(true) }
      expect(weapon.command('thrash', orc, forcert_count: 1)).to eq('weapon thrash #12345')
      regex = weapon.results_regex('thrash')
      expect(regex).to match('You complete your assault.')
      expect(regex).to match('Guardant Thrusts may not be activated within 60 seconds of a Multi-Strike.')
      expect(regex).not_to match('Roundtime: 5 sec.')
    end

    it "leaves the roundtime refusal to dothistimeout's own wait-and-resend" do
      expect(cman.results_regex('bullrush')).not_to match('...wait 3 seconds.')
      expect(cman.results_regex('bullrush')).not_to match('Wait 1 sec.')
    end

    it 'still rejects an unknown technique by name' do
      expect { cman.use('bullrus') }.to raise_error(ArgumentError, /The referenced CMan skill bullrus is invalid/)
    end
  end

  describe 'effects listed by Integer id' do
    # The XML parser lists every Buffs/Debuffs/Cooldowns entry under its name
    # and its Integer id; neither form may break the name lookups.
    before do
      expiry = Time.now.to_f + 600
      XMLData.save_dialogs('Cooldowns', { 211 => expiry, 'Berserk' => expiry })
      XMLData.save_dialogs('Buffs', { 1109 => expiry, 'Enh. Strength (+10)' => expiry })
    end

    it 'still checks availability, cost and buffs by name' do
      expect(cman.available?('bullrush')).to be(true)
      expect(cman.cost('burst')).to eq(stamina: 30)
      expect(cman.buff_active?('surge')).to be(true)
      expect(warcry.buff_active?('holler')).to be(false)
      expect(weapon.affordable?('cyclone')).to be(true)
      expect(Lich::Gemstone::PSMS.available?('berserk')).to be(false)
    end

    it "reads a snapshot, so the game thread can add effects mid-check" do
      # to_h is the parser's live Hash; adding a key to a Hash while it is being
      # iterated raises, in the thread doing the adding
      live = {}
      late_arrival = Object.new
      late_arrival.define_singleton_method(:to_s) { live['Late Effect'] = Time.now.to_f + 600; 'late arrival' }
      live[late_arrival] = Time.now.to_f + 600
      registry = double('Effects registry', to_h: live)
      expect(Lich::Gemstone::PSMS.effect_active?(registry, 'nothing listed')).to be(false)
      expect(live).to have_key('Late Effect')
    end

    it 'finds an effect by its id' do
      expect(Lich::Gemstone::PSMS.effect_active?(Effects::Cooldowns, 211)).to be(true)
      expect(Lich::Gemstone::PSMS.effect_active?(Effects::Cooldowns, 212)).to be(false)
    end
  end

  describe '.use' do
    let(:stuck) { "You don't seem to be able to move to do that." }

    before { allow(Lich::Gemstone::PSMS).to receive(:sleep) }

    it 'sends once more after regaining control' do
      sent = game_replies(stuck, 'You dip your shoulder and rush towards an orc!')
      allow(Lich::Gemstone::PSMS).to receive(:clear).and_return([], ['You regain control of your senses!'])
      expect(cman.use('bullrush', orc)).to eq('You dip your shoulder and rush towards an orc!')
      expect(sent).to eq(['cman bullrush #12345'] * 2)
    end

    it 'sends once more after the restricting force dissolves' do
      sent = game_replies(stuck, 'You dip your shoulder and rush towards an orc!')
      allow(Lich::Gemstone::PSMS).to receive(:clear).and_return(['The restricting force that envelops you dissolves away.'])
      expect(cman.use('bullrush', orc)).to eq('You dip your shoulder and rush towards an orc!')
      expect(sent.size).to eq(2)
    end

    it 'does not send again if control never returns' do
      sent = game_replies(stuck, 'never sent')
      allow(Lich::Gemstone::PSMS).to receive(:clear).and_return([])
      expect(cman.use('bullrush', orc)).to eq(stuck)
      expect(sent.size).to eq(1)
    end

    it 'does not send an unavailable technique' do
      effects('Debuffs', 'Overexerted')
      expect(Lich::Gemstone::PSMS).not_to receive(:dothistimeout)
      expect(cman.use('bullrush', orc)).to be_nil
    end
  end

  describe 'CMan.coup_ready?' do
    it 'asks the tracked creature at the trained rank' do
      creature = double('CreatureInstance')
      allow(Lich::Gemstone::Creature).to receive(:[]).with('12345').and_return(creature)
      expect(creature).to receive(:coup_eligible?).with(2).and_return(true)
      expect(cman.coup_ready?(orc)).to be(true)
    end

    it 'is nil for an untracked target' do
      allow(Lich::Gemstone::Creature).to receive(:[]).and_return(nil)
      expect(cman.coup_ready?(orc)).to be_nil
    end
  end

  describe 'PSMS.mstrike_available?' do
    it 'needs 5 ranks of Multi Opponent Combat open, 30 focused' do
      expect(Lich::Gemstone::PSMS.mstrike_available?).to be(false)
      ranks('skill.multi_opponent_combat' => 10)
      expect(Lich::Gemstone::PSMS.mstrike_available?).to be(true)
      expect(Lich::Gemstone::PSMS.mstrike_available?(focused: true)).to be(false)
      ranks('skill.multi_opponent_combat' => 30)
      expect(Lich::Gemstone::PSMS.mstrike_available?(focused: true)).to be(true)
    end

    it 'is unavailable while overexerted' do
      ranks('skill.multi_opponent_combat' => 30)
      effects('Debuffs', 'Overexerted')
      expect(Lich::Gemstone::PSMS.mstrike_available?).to be(false)
    end

    it 'is free, even at 0 stamina, outside its recovery period' do
      ranks('skill.multi_opponent_combat' => 50)
      XMLData.stamina = 0
      expect(Lich::Gemstone::PSMS.mstrike_available?).to be(true)
    end

    it 'needs more stamina than its cost while recovering' do
      ranks('skill.multi_opponent_combat' => 50)
      allow(Lich::Gemstone::QStrike).to receive(:mstrike_cost).and_return(25)
      XMLData.stamina = 0
      expect(Lich::Gemstone::PSMS.mstrike_available?).to be(false)
      XMLData.stamina = 26
      expect(Lich::Gemstone::PSMS.mstrike_available?).to be(true)
    end
  end
end
