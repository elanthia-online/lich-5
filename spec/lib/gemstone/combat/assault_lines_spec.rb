# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'gemstone/combat/defs/assaults'
require 'gemstone/combat/defs/attacks'
require 'gemstone/combat/parser'

# Assault technique lines lifted from GSIV session logs (2026-10..2027-01),
# links intact, names replaced. Another player's assault had no def at all,
# and two of our own closing lines were not read.
RSpec.describe Lich::Gemstone::Combat::Parser do
  def bolded(id, noun, name, article = 'a')
    %(<pushBold/>#{article} <a exist="#{id}" noun="#{noun}">#{name}</a><popBold/>)
  end

  def pc(text = 'Nisugi') = %(<a exist="-10966483" noun="Nisugi">#{text}</a>)

  let(:golem) { bolded(351_000_001, 'golem', 'behemothic gorefrost golem') }
  let(:pata) { %(<a exist="229759961" noun="pata">enruned golvern pata</a>) }

  describe 'our own closing lines' do
    it 'reads the flurry broken with one blade' do
      line = "Distracted, you hesitate, and your assault is broken.  You give the blade of your #{pata} a quick, sweeping flick of annoyance as you lower it."
      expect(described_class.parse_assault_end(line)).to eq(:flurry)
    end

    it 'still reads the flurry broken with two blades' do
      line = 'Distracted, you hesitate, and your assault is broken.  You give your blades a quick, sweeping flick of annoyance as you lower them.'
      expect(described_class.parse_assault_end(line)).to eq(:flurry)
    end

    it 'reads the end of a fury' do
      line = 'You draw back and take a slow, steady breath, recentering yourself for the fight.'
      expect(described_class.parse_assault_end(line)).to eq(:fury)
    end

    it 'reads a broken fury, not as the pummel or guardant thrust wording that starts the same' do
      line = 'Distracted, you hesitate, and in doing so lose the rhythm of your assault.  You take a shaky breath and recenter yourself for the fight.'
      expect(described_class.parse_assault_end(line)).to eq(:fury)
    end

    it 'opens the fury bracket on its own opener, with the target' do
      line = "With a percussive snap, you shake out your arms in quick succession and bear down on #{golem} in a fury!"
      result = described_class.parse_assault_start(line)
      expect(result[:name]).to eq(:fury)
      expect(result[:target]).to include('gorefrost golem')
      expect(described_class.parse_attack(line)[:name]).to eq(:fury)
    end

    it 'keeps the other assaults on their own closing lines' do
      pummel = 'Distracted, you hesitate, and in doing so lose the rhythm of your assault.  You return to the ready with a final, frustrated flick of your spikestar.'
      expect(described_class.parse_assault_end(pummel)).to eq(:pummel)
    end
  end

  describe "another player's assault" do
    def expect_attack(line, name, target: 351_000_001)
      result = described_class.parse_attack(line)
      expect(result).not_to be_nil, "no def matched: #{line}"
      expect(result[:name]).to eq(name)
      expect(result[:attacker]).to include(id: -10_966_483, name: 'Nisugi')
      expect(result[:inbound]).to be_nil
      if target
        expect(result[:target][:id]).to eq(target)
      else
        expect(result[:target]).to eq({})
      end
      result
    end

    it 'reads the flurry opener with one weapon' do
      expect_attack("#{pc} rotates #{pc('his')} wrist, #{pc('his')} #{pata} executing a casual spin as #{pc('he')} advances upon #{golem}!", :flurry)
    end

    it 'reads the flurry opener with two weapons' do
      swords = %(<a exist="1" noun="longsword">white ora longsword</a> and <a exist="2" noun="longsword">eonake longsword</a>)
      expect_attack("#{pc} rotates #{pc('her')} wrists, #{pc('her')} #{swords} executing a casual spin as #{pc('she')} advances upon #{golem}!", :flurry)
    end

    it 'reads the flurry rounds, one blade and two' do
      the_golem = bolded(351_000_001, 'golem', 'gorefrost golem', 'the')
      expect_attack("#{pc("Nisugi's")} flashing blade, hypnotic in its fluidity, slices toward #{the_golem} at the apex of its deadly arc!", :flurry)
      expect_attack("#{pc("Nisugi's")} flashing blades, hypnotic in their fluidity, slice toward #{the_golem} at the apex of their deadly arc!", :flurry)
    end

    it 'reads the flurry round that names no target, and takes nobody as its target' do
      expect_attack("Flowing with deadly grace, #{pc} smoothly reverses the direction of #{pc('his')} blade and slashes again!", :flurry, target: nil)
    end

    it 'reads the fury opener and its rounds' do
      expect_attack("With a percussive snap, #{pc} shakes out #{pc('his')} arms in quick succession and bears down on #{golem} in a fury!", :fury)
      expect_attack("Relentless in #{pc('his')} assault, #{pc} unleashes a frenzy of violence upon #{golem}!", :relentless_assault)
    end

    it 'reads the pummel opener and its rounds' do
      star = %(<a exist="3" noun="spikestar">kelyn spikestar</a>)
      expect_attack("#{pc} takes a menacing step toward #{golem}, sweeping #{pc('his')} #{star} out low to #{pc('his')} side in #{pc('his')} advance.", :pummel)
      expect_attack("With deliberate brutality, #{pc} brings #{pc('his')} #{star} around to pummel #{golem}!", :pummel)
    end

    it 'reads the pummel opener with two weapons' do
      stars = %(<a exist="3" noun="star">coraesine morning star</a> and <a exist="6" noun="spikestar">xazkruvrixis spikestar</a>)
      expect_attack("#{pc} takes a menacing step toward #{golem}, both #{stars} held low to #{pc('his')} sides and angled outward in #{pc('his')} advance.", :pummel)
    end

    it 'files a flurry opened on us as inbound' do
      result = described_class.parse_attack("#{pc} rotates #{pc('his')} wrist, #{pc('his')} #{pata} executing a casual spin as #{pc('he')} advances on you!")
      expect(result).to include(name: :flurry, inbound: true)
      expect(result[:attacker][:id]).to eq(-10_966_483)
    end

    it 'reads the thrash round and still reads its opener' do
      blade = %(<a exist="4" noun="claidhmore">coraesine claidhmore</a>)
      expect_attack("#{pc} brings #{pc('his')} #{blade} around in a tight arc to batter #{golem} into submission!", :thrash)
      expect_attack("#{pc} rushes #{golem}, raising #{pc('his')} #{blade} high to deliver a sound thrashing!", :thrash)
    end

    it 'reads the guardant thrust round' do
      pole = %(<a exist="5" noun="nagimaki">nagimaki</a>)
      expect_attack("#{pc} lunges at #{golem}, guiding #{pc('her')} #{pole} with both hands in a powerful thrust!", :guardant_thrust)
    end

    it 'does not open or close our own assault bracket' do
      opener = "#{pc} rotates #{pc('his')} wrist, #{pc('his')} #{pata} executing a casual spin as #{pc('he')} advances upon #{golem}!"
      broken = "#{pc} hesitates, #{pc('his')} assault broken.  #{pc} gives the blade of #{pc('his')} #{pata} a quick, sweeping flick as #{pc('he')} lowers it."
      calm = "#{pc} draws back and takes a slow, steady breath, visibly calming #{pc('himself')}."
      expect(described_class.parse_assault_start(opener)).to be_nil
      [broken, calm].each { |line| expect(described_class.parse_assault_end(line)).to be_nil }
    end
  end

  describe 'our own rounds, unchanged' do
    it 'still files our flurry and fury lines as ours' do
      golem_line = "With fluid motion, you guide your flashing blade, slicing toward #{bolded(351_000_001, 'golem', 'gorefrost golem', 'the')} at the apex of its deadly arc!"
      result = described_class.parse_attack(golem_line)
      expect(result[:name]).to eq(:flurry)
      expect(result[:attacker]).to be_nil

      relentless = described_class.parse_attack("Relentless in your assault, you unleash a frenzy of violence upon #{golem}!")
      expect(relentless[:name]).to eq(:relentless_assault)
      expect(relentless[:attacker]).to be_nil
    end
  end
  # Mined from session logs 2026-01..2027-01: 48 openers (arrows and bolts,
  # seven containers) and 136 repeats, none of which matched a def.
  describe "another player's barrage" do
    let(:his) { pc('his') }

    it 'reads the opener with a bow or a crossbow, naming the archer and no target' do
      %w[arrows bolts].each do |ammo|
        line = "Drawing several #{ammo} from #{his} <a exist=\"229759970\" noun=\"quiver\">quiver</a>, #{pc} grips them loosely between #{his} fingers in preparation for a rapid barrage."
        attack = described_class.parse_attack(line)
        expect(attack).to include(name: :barrage)
        expect(attack[:attacker]).to include(id: -10_966_483)
        expect(attack[:target]).to eq({})
        expect(described_class.parse_assault_start(line)).to be_nil
      end
    end

    it 'reads the repeat' do
      attack = described_class.parse_attack("Nocking another arrow to #{pc('her')} bowstring, #{pc} swiftly draws back and looses again!")
      expect(attack).to include(name: :barrage)
      expect(attack[:attacker]).to include(id: -10_966_483)
      expect(attack[:target]).to eq({})
    end

    it 'leaves our own opener to the assault bracket' do
      line = 'Drawing several arrows from your <a exist="229759970" noun="quiver">quiver</a>, you grip them loosely between your fingers in preparation for a rapid barrage.'
      expect(described_class.parse_assault_start(line)).to include(name: :barrage)
    end
  end
end
