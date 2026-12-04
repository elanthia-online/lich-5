# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'gemstone/combat/parser'
require 'gemstone/combat/processor'

# CMAN Swiftkick leaves its target "enraged" until it "calms down slightly"
# (#2484). Lines are from GS4 XML logs, player names replaced.
RSpec.describe 'Swiftkick enraged status' do
  statuses = Lich::Gemstone::Combat::Definitions::Statuses

  def bolded(id, noun, name, article: 'A')
    %(<pushBold/>#{article} <a exist="#{id}" noun="#{noun}">#{name}</a><popBold/>)
  end

  def pronoun(id, noun, word)
    %(<pushBold/><a exist="#{id}" noun="#{noun}">#{word}</a><popBold/>)
  end

  let(:player) { '<a exist="-10000001" noun="Kicker">Kicker</a>' }

  describe 'Statuses.parse' do
    it 'adds :enraged from the caster success line' do
      line = "You swiftly place your kick!  #{bolded(11_464_548, 'fanatic', 'deathsworn fanatic', article: 'The')} seems enraged!"
      expect(statuses.parse(line)).to include(status: :enraged, action: :add)
    end

    it 'adds :enraged from the bystander success line' do
      line = "#{player} delivers a well placed kick!  #{bolded(930_536_575, 'disciple', 'gigas disciple', article: 'The')} appears enraged!"
      expect(statuses.parse(line)).to include(status: :enraged, action: :add)
    end

    it 'removes :enraged when a creature calms down (pronoun wrapped in a link)' do
      line = "#{bolded(11_464_548, 'fanatic', 'deathsworn fanatic')} calms down slightly, catching " \
             "#{pronoun(11_464_548, 'fanatic', 'her')} breath."
      expect(statuses.parse(line)).to include(status: :enraged, action: :remove)
    end

    it 'matches the plain-text removal line' do
      expect(statuses.parse('A flayed gigas disciple calms down slightly, catching his breath.'))
        .to include(status: :enraged, action: :remove)
    end

    it 'ignores a creature kicking us' do
      line = "#{bolded(100_041_091, 'ghast', 'cadaverous tatterdemalion ghast')} delivers a well placed kick!  You feel enraged!"
      expect(statuses.parse(line)).to be_nil
    end

    it 'ignores a creature kicking another player' do
      line = "#{bolded(120_390_734, 'buccaneer', 'garish revenant buccaneer')} delivers a well placed kick!  #{player} appears enraged!"
      expect(statuses.parse(line)).to be_nil
    end

    it 'ignores a player calming down' do
      expect(statuses.parse("#{player} calms down slightly, catching his breath.")).to be_nil
    end

    it 'ignores failed kicks' do
      expect(statuses.parse('You stumble and only manage to turn your ankle!')).to be_nil
      line = "#{bolded(11_588_614, 'sentinel', 'veiled sentinel', article: 'The')} is annoyed, but otherwise unaffected."
      expect(statuses.parse(line)).to be_nil
    end

    it 'leaves the Calm break line removing :calm' do
      line = "#{bolded(1, 'berserker', 'tattooed gigas berserker')} is enraged by your attack!"
      expect(statuses.parse(line)).to include(status: :calm, action: :remove)
    end
  end

  describe 'applied through the processor' do
    let(:creature_class) do
      Class.new do
        attr_reader :id, :name, :noun, :statuses

        def initialize(id, name)
          @id = id
          @name = name
          @noun = name.split.last
          @statuses = []
        end

        def add_status(status, _value = nil) = @statuses |= [status.to_s]
        def remove_status(status) = @statuses.delete(status.to_s)
        def has_status?(status) = @statuses.include?(status.to_s)
        def add_damage(_amount); end
        def add_injury(_part, _rank); end
        def injuries = {}
        def add_stun_estimate(_rounds, at: nil); end
        def dead? = false
        def crtr_flag?(_flag) = false
        def prone? = has_status?('prone')
      end
    end

    let(:fanatic) { creature_class.new(11_464_548, 'deathsworn fanatic') }
    let(:buccaneer) { creature_class.new(120_390_734, 'garish revenant buccaneer') }

    before do
      stub_const('Lich::Gemstone::Combat::Tracker', Module.new)
      allow(Lich::Gemstone::Combat::Tracker).to receive(:settings).and_return(
        track_statuses: true, track_ucs: false, emit_attacks: false,
        track_damage: true, track_wounds: true
      )
      allow(Lich::Gemstone::Combat::Tracker).to receive(:debug?).and_return(false)
      stub_const('Lich::Common::Events', Module.new)
      allow(Lich::Common::Events).to receive(:emit)
      allow(Lich::Common::Events).to receive(:any_for?).and_return(false)
      by_id = { fanatic.id => fanatic, buccaneer.id => buccaneer }
      registry = Class.new do
        define_singleton_method(:[]) { |id| by_id[id] }
        define_singleton_method(:all) { by_id.values }
      end
      stub_const('Lich::Gemstone::Combat::Creature', registry)
      %i[@death_watch @death_announced @held_cast @held_pre_flares @deferred_emits
         @running_spells @spell_victims_dead @running_room].each do |iv|
        Lich::Gemstone::Combat::Processor.instance_variable_set(iv, nil)
      end
    end

    def run(lines)
      processor = Lich::Gemstone::Combat::Processor
      processor.parse_events(lines + ['<prompt time="100">&gt;</prompt>']).each { |e| processor.persist_event(e) }
    end

    it 'enrages the kicked creature, then clears it when it calms down' do
      run([
            "You spin around behind #{bolded(fanatic.id, 'fanatic', 'deathsworn fanatic', article: 'a')}, attempting a swiftkick!",
            '[SMR result: 112 (Open d100: -55)]',
            "You swiftly place your kick!  #{bolded(fanatic.id, 'fanatic', 'deathsworn fanatic', article: 'The')} seems enraged!",
            'Roundtime: 2 sec.'
          ])
      expect(fanatic.statuses).to include('enraged')

      run(["#{bolded(fanatic.id, 'fanatic', 'deathsworn fanatic')} calms down slightly, catching " \
           "#{pronoun(fanatic.id, 'fanatic', 'her')} breath."])
      expect(fanatic.statuses).not_to include('enraged')
    end

    it 'enrages a creature another player kicked' do
      run([
            "#{player} spins around behind #{bolded(fanatic.id, 'fanatic', 'deathsworn fanatic', article: 'a')}, attempting a swiftkick!",
            "#{player} delivers a well placed kick!  #{bolded(fanatic.id, 'fanatic', 'deathsworn fanatic', article: 'The')} appears enraged!"
          ])
      expect(fanatic.statuses).to include('enraged')
    end

    it 'does not enrage a creature that kicked us' do
      run(["#{bolded(buccaneer.id, 'buccaneer', 'garish revenant buccaneer')} delivers a well placed kick!  You feel enraged!"])
      expect(buccaneer.statuses).not_to include('enraged')
    end
  end
end
