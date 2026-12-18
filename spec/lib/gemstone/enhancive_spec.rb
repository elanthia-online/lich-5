# frozen_string_literal: true

require_relative '../../spec_helper'

require 'rexml/document'
require 'rexml/streamlistener'
require "common/spell"
require "attributes/skills"

# Load spell data from fixture (spec_helper provides the path)
load_spell_data

# Spellsong mock for Gemstone testing
module Lich
  module Common
    class Spell
      class Spellsong
        def self.timeleft
          return 0.0
        end
      end
    end
  end unless defined?(Lich::Common::Spell::Spellsong)
end

require "common/sharedbuffer"
require "common/buffer"
require "games"
require "gemstone/overwatch"
require "gemstone/infomon"
require "attributes/stats"
require "attributes/resources"
require "attributes/enhancive"
require "gemstone/currency"
require "gemstone/infomon/status"
require "gemstone/experience"
require "util/util"
require "gemstone/psms"
require "gemstone/psms/ascension"

# Add respond method to Infomon for tests (only if not already defined)
unless Lich::Gemstone::Infomon.respond_to?(:respond)
  module Lich
    module Gemstone
      module Infomon
        def self.respond(msg)
          puts msg if ENV['DEBUG']
          msg # Return msg for specs that depend on return value (e.g., Infomon.show)
        end
      end
    end
  end
end

RSpec.describe Lich::Gemstone::Enhancive do
  before(:each) do
    Lich::Gemstone::Infomon.reset!
  end

  describe "stat accessors" do
    it "returns OpenStruct with value and cap" do
      Lich::Gemstone::Infomon.set("enhancive.stat.strength", 41)
      result = Lich::Gemstone::Enhancive.strength
      expect(result).to be_a(OpenStruct)
      expect(result.value).to eq(41)
      expect(result.cap).to eq(40)
    end

    it "provides shorthand aliases (str, con, etc.)" do
      Lich::Gemstone::Infomon.set("enhancive.stat.strength", 35)
      Lich::Gemstone::Infomon.set("enhancive.stat.constitution", 20)
      expect(Lich::Gemstone::Enhancive.str).to eq(35)
      expect(Lich::Gemstone::Enhancive.con).to eq(20)
    end

    it "returns 0 for unset stats" do
      expect(Lich::Gemstone::Enhancive.strength.value).to eq(0)
      expect(Lich::Gemstone::Enhancive.str).to eq(0)
    end

    it "detects over-cap stats" do
      Lich::Gemstone::Infomon.set("enhancive.stat.strength", 41)
      Lich::Gemstone::Infomon.set("enhancive.stat.agility", 44)
      Lich::Gemstone::Infomon.set("enhancive.stat.wisdom", 30)
      expect(Lich::Gemstone::Enhancive.stat_over_cap?(:strength)).to be(true)
      expect(Lich::Gemstone::Enhancive.stat_over_cap?(:agility)).to be(true)
      expect(Lich::Gemstone::Enhancive.stat_over_cap?(:wisdom)).to be(false)
    end

    it "returns list of over-cap stats" do
      Lich::Gemstone::Infomon.set("enhancive.stat.strength", 41)
      Lich::Gemstone::Infomon.set("enhancive.stat.agility", 44)
      Lich::Gemstone::Infomon.set("enhancive.stat.wisdom", 30)
      over_cap = Lich::Gemstone::Enhancive.over_cap_stats
      expect(over_cap).to include(:strength, :agility)
      expect(over_cap).not_to include(:wisdom)
    end
  end

  describe "skill accessors" do
    it "returns OpenStruct with ranks, bonus, and cap" do
      Lich::Gemstone::Infomon.set("enhancive.skill.edged_weapons.ranks", 10)
      Lich::Gemstone::Infomon.set("enhancive.skill.edged_weapons.bonus", 50)
      result = Lich::Gemstone::Enhancive.edged_weapons
      expect(result).to be_a(OpenStruct)
      expect(result.ranks).to eq(10)
      expect(result.bonus).to eq(50)
      expect(result.cap).to eq(50)
    end

    it "provides shorthand aliases" do
      Lich::Gemstone::Infomon.set("enhancive.skill.edged_weapons.bonus", 45)
      expect(Lich::Gemstone::Enhancive.edgedweapons.bonus).to eq(45)
    end

    it "detects over-cap skills" do
      Lich::Gemstone::Infomon.set("enhancive.skill.ambush.bonus", 52)
      Lich::Gemstone::Infomon.set("enhancive.skill.dodging.bonus", 48)
      expect(Lich::Gemstone::Enhancive.skill_over_cap?(:ambush)).to be(true)
      expect(Lich::Gemstone::Enhancive.skill_over_cap?(:dodging)).to be(false)
    end
  end

  describe "resource accessors" do
    it "returns value and correct cap per resource" do
      Lich::Gemstone::Infomon.set("enhancive.resource.max_mana", 18)
      Lich::Gemstone::Infomon.set("enhancive.resource.max_health", 14)
      Lich::Gemstone::Infomon.set("enhancive.resource.mana_recovery", 30)

      expect(Lich::Gemstone::Enhancive.max_mana.value).to eq(18)
      expect(Lich::Gemstone::Enhancive.max_mana.cap).to eq(600)
      expect(Lich::Gemstone::Enhancive.max_health.value).to eq(14)
      expect(Lich::Gemstone::Enhancive.max_health.cap).to eq(300)
      expect(Lich::Gemstone::Enhancive.mana_recovery.value).to eq(30)
      expect(Lich::Gemstone::Enhancive.mana_recovery.cap).to eq(50)
    end

    it "provides convenience aliases" do
      Lich::Gemstone::Infomon.set("enhancive.resource.max_mana", 18)
      expect(Lich::Gemstone::Enhancive.mana.value).to eq(18)
    end
  end

  describe "spell accessors" do
    it "returns array of spell numbers" do
      Lich::Gemstone::Infomon.set("enhancive.spells", "215,506,1109")
      expect(Lich::Gemstone::Enhancive.spells).to eq([215, 506, 1109])
    end

    it "returns empty array when no spells" do
      expect(Lich::Gemstone::Enhancive.spells).to eq([])
    end

    it "checks for specific spell knowledge" do
      Lich::Gemstone::Infomon.set("enhancive.spells", "215,506,1109")
      expect(Lich::Gemstone::Enhancive.knows_spell?(215)).to be(true)
      expect(Lich::Gemstone::Enhancive.knows_spell?(101)).to be(false)
    end
  end

  describe "statistics accessors" do
    it "returns item count, property count, total amount" do
      Lich::Gemstone::Infomon.set("enhancive.stats.item_count", 42)
      Lich::Gemstone::Infomon.set("enhancive.stats.property_count", 134)
      Lich::Gemstone::Infomon.set("enhancive.stats.total_amount", 910)

      expect(Lich::Gemstone::Enhancive.item_count).to eq(42)
      expect(Lich::Gemstone::Enhancive.property_count).to eq(134)
      expect(Lich::Gemstone::Enhancive.total_amount).to eq(910)
    end

    it "uses the last item count change until a totals parse timestamp exists" do
      infomon = Lich::Gemstone::Infomon
      timestamp = Time.utc(2026, 1, 1)
      infomon.upsert(key: "enhancive.stats.item_count", value: 42, updated_at: timestamp.to_f)
      expect(described_class.last_updated).to eq(timestamp)

      parsed_at = timestamp + 60
      infomon.set("enhancive.parsed_at", parsed_at.to_i * 1_000_000_000)
      expect(described_class.last_updated).to eq(parsed_at)
    end
  end

  describe "active state" do
    it "returns true when enhancives are on" do
      Lich::Gemstone::Infomon.set("enhancive.active", true)
      expect(Lich::Gemstone::Enhancive.active?).to be(true)
    end

    it "returns false when enhancives are off" do
      Lich::Gemstone::Infomon.set("enhancive.active", false)
      expect(Lich::Gemstone::Enhancive.active?).to be(false)
    end

    it "returns false when not set" do
      expect(Lich::Gemstone::Enhancive.active?).to be(false)
    end

    { true => 1, false => 0 }.each do |active, stored_value|
      it "returns #{active} when loading the persisted state into a cold cache" do
        infomon = Lich::Gemstone::Infomon
        # Persist synchronously so this exercises SQLite's boolean representation
        # without depending on the asynchronous writer's scheduling.
        infomon.mutex.synchronize do
          infomon.upsert(key: "enhancive.active", value: active)
        end

        expect(Lich::Gemstone::Enhancive.active?).to be(active)
        expect(infomon.get("enhancive.active")).to eq(stored_value)
      end
    end
  end

  describe "pauses" do
    it "returns the number of pauses available" do
      Lich::Gemstone::Infomon.set("enhancive.pauses", 1233)
      expect(Lich::Gemstone::Enhancive.pauses).to eq(1233)
    end

    it "returns 0 when not set" do
      expect(Lich::Gemstone::Enhancive.pauses).to eq(0)
    end
  end

  describe "reset_all" do
    it "resets all enhancive values to 0" do
      Lich::Gemstone::Infomon.set("enhancive.stat.strength", 41)
      Lich::Gemstone::Infomon.set("enhancive.skill.ambush.bonus", 52)
      Lich::Gemstone::Infomon.set("enhancive.resource.max_mana", 18)
      Lich::Gemstone::Infomon.set("enhancive.spells", "215,506")
      Lich::Gemstone::Infomon.set("enhancive.stats.item_count", 42)

      Lich::Gemstone::Enhancive.reset_all
      Lich::Gemstone::Infomon.flush # Drain async SQL queue before reading results

      expect(Lich::Gemstone::Enhancive.strength.value).to eq(0)
      expect(Lich::Gemstone::Enhancive.ambush.bonus).to eq(0)
      expect(Lich::Gemstone::Enhancive.max_mana.value).to eq(0)
      expect(Lich::Gemstone::Enhancive.spells).to eq([])
      expect(Lich::Gemstone::Enhancive.item_count).to eq(0)
    end
  end
end

RSpec.describe Lich::Gemstone::Infomon::Parser, "enhancive patterns" do
  before(:each) do
    Lich::Gemstone::Infomon.reset!
  end

  context "enhancive totals parsing" do
    it "parses complete inventory enhancive totals output" do
      output = <<~EnhanciveTotals
        Stats:
              Strength (STR): 41/40
          Constitution (CON): 37/40
             Dexterity (DEX): 40/40
               Agility (AGI): 44/40
            Discipline (DIS): 40/40
                  Aura (AUR):  6/40
                 Logic (LOG): 20/40
             Intuition (INT): 35/40
                Wisdom (WIS): 41/40
        Skills:
                   Spirit Mana Control Ranks:  5/50
                              Survival Ranks:  9/50
                     Two Weapon Combat Bonus: 19/50
                             Armor Use Bonus:  8/50
                      Combat Maneuvers Bonus: 20/50
                         Edged Weapons Bonus: 50/50
                    Two-Handed Weapons Bonus:  5/50
                        Ranged Weapons Bonus: 50/50
                                Ambush Bonus: 52/50
                               Dodging Bonus: 48/50
                         Harness Power Bonus:  8/50
                   Spirit Mana Control Bonus:  9/50
                  Elemental Lore - Air Bonus:  3/50
                Elemental Lore - Earth Bonus:  3/50
            Spiritual Lore - Blessings Bonus: 50/50
            Spiritual Lore - Summoning Bonus: 47/50
          Mental Lore - Transformation Bonus: 31/50
                              Survival Bonus:  4/50
                       Disarming Traps Bonus:  5/50
                   Stalking and Hiding Bonus: 52/50
                            Perception Bonus:  2/50

        Resources:
                  Max Mana:  18/600
                Max Health:  14/300
               Max Stamina:  21/300
             Mana Recovery:  30/50
          Stamina Recovery:  43/50

        Self Knowledge Spells:
          215, 506, 1109

        Statistics:
          Enhancive Items: 42
          Enhancive Properties: 134
          Total Enhancive Amount: 910

        For more details, see INVENTORY ENHANCIVE TOTALS DETAILS.
      EnhanciveTotals

      output.split("\n").each { |line| Lich::Gemstone::Infomon::Parser.parse(line) }
      Lich::Gemstone::Infomon.flush # Drain async SQL queue before reading results

      # Check stats
      expect(Lich::Gemstone::Enhancive.strength.value).to eq(41)
      expect(Lich::Gemstone::Enhancive.constitution.value).to eq(37)
      expect(Lich::Gemstone::Enhancive.agility.value).to eq(44)
      expect(Lich::Gemstone::Enhancive.wisdom.value).to eq(41)

      # Check skills
      expect(Lich::Gemstone::Enhancive.spirit_mana_control.ranks).to eq(5)
      expect(Lich::Gemstone::Enhancive.two_weapon_combat.bonus).to eq(19)
      expect(Lich::Gemstone::Enhancive.edged_weapons.bonus).to eq(50)
      expect(Lich::Gemstone::Enhancive.ambush.bonus).to eq(52)
      expect(Lich::Gemstone::Enhancive.stalking_and_hiding.bonus).to eq(52)

      # Check resources
      expect(Lich::Gemstone::Enhancive.max_mana.value).to eq(18)
      expect(Lich::Gemstone::Enhancive.max_health.value).to eq(14)
      expect(Lich::Gemstone::Enhancive.mana_recovery.value).to eq(30)

      # Check spells
      expect(Lich::Gemstone::Enhancive.spells).to eq([215, 506, 1109])
      expect(Lich::Gemstone::Enhancive.knows_spell?(215)).to be(true)
      expect(Lich::Gemstone::Enhancive.knows_spell?(1109)).to be(true)

      # Check statistics
      expect(Lich::Gemstone::Enhancive.item_count).to eq(42)
      expect(Lich::Gemstone::Enhancive.property_count).to eq(134)
      expect(Lich::Gemstone::Enhancive.total_amount).to eq(910)
    end

    it "handles 'No enhancive item bonuses found' by resetting all values" do
      # Set some values first
      Lich::Gemstone::Infomon.set("enhancive.stat.strength", 41)
      Lich::Gemstone::Infomon.set("enhancive.skill.ambush.bonus", 52)

      Lich::Gemstone::Infomon::Parser.parse("No enhancive item bonuses found.")

      expect(Lich::Gemstone::Enhancive.strength.value).to eq(0)
      expect(Lich::Gemstone::Enhancive.ambush.bonus).to eq(0)
    end

    it "resets all values before parsing new data (flush semantics)" do
      # Set an old value that won't be in the new output
      Lich::Gemstone::Infomon.set("enhancive.stat.influence", 30)
      Lich::Gemstone::Infomon.set("enhancive.skill.climbing.bonus", 20)

      # Parse minimal output (only has strength)
      output = <<~MinimalOutput
        Stats:
              Strength (STR): 10/40
        Skills:

        Resources:

        Self Knowledge Spells:

        Statistics:
          Enhancive Items: 1
          Enhancive Properties: 1
          Total Enhancive Amount: 10

        For more details, see INVENTORY ENHANCIVE TOTALS DETAILS.
      MinimalOutput

      output.split("\n").each { |line| Lich::Gemstone::Infomon::Parser.parse(line) }
      Lich::Gemstone::Infomon.flush # Drain async SQL queue before reading results

      # New value should be set
      expect(Lich::Gemstone::Enhancive.strength.value).to eq(10)
      # Old values should be reset to 0
      expect(Lich::Gemstone::Enhancive.climbing.bonus).to eq(0)
    end
  end

  context "enhancive active state" do
    it "sets enhancive.active to true on EnhanciveOn patterns" do
      test_patterns = [
        "You are now accepting the benefits of your enhancive inventory items.",
        "You are already accepting the benefits of any and all enhancive items in your inventory.",
        "You are currently accepting the benefits of any and all enhancive items in your inventory."
      ]

      test_patterns.each do |pattern|
        Lich::Gemstone::Infomon.set("enhancive.active", false)
        Lich::Gemstone::Infomon::Parser.parse(pattern)
        expect(Lich::Gemstone::Enhancive.active?).to be(true), "Failed for pattern: #{pattern}"
      end
    end

    it "sets enhancive.active to false on EnhanciveOff patterns" do
      test_patterns = [
        "You are no longer accepting the benefits of your enhancive inventory items.",
        "You already are not accepting the benefits of any enhancive items in your inventory.",
        "You are not currently accepting the benefit of any enhancive items in your inventory."
      ]

      test_patterns.each do |pattern|
        Lich::Gemstone::Infomon.set("enhancive.active", true)
        Lich::Gemstone::Infomon::Parser.parse(pattern)
        expect(Lich::Gemstone::Enhancive.active?).to be(false), "Failed for pattern: #{pattern}"
      end
    end
  end

  context "enhancive pauses" do
    it "parses enhancive pauses count" do
      Lich::Gemstone::Infomon::Parser.parse("You currently have 1233 enhancive pauses available.")
      expect(Lich::Gemstone::Enhancive.pauses).to eq(1233)
    end

    it "handles singular pause" do
      Lich::Gemstone::Infomon::Parser.parse("You currently have 1 enhancive pause available.")
      expect(Lich::Gemstone::Enhancive.pauses).to eq(1)
    end
  end
end
