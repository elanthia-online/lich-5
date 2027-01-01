# frozen_string_literal: true

require_relative '../../../spec_helper'
require_relative '../../../../lib/dragonrealms/drinfomon/drsymbiosis'

# Every game line below is verbatim from DragonRealms logs.
RSpec.describe Lich::DragonRealms::DRSymbiosis do
  let(:recall) { 'You recall the exact details of the Resolve symbiosis, preparing to integrate it with the next spell you cast.' }
  let(:already) { "But you've already prepared the Resolve symbiosis!" }
  let(:consumed) { 'Familiar streams of magic blend with the weave of your Rage of the Clans spell and you feel your discipline increase.' }
  let(:consumed_agility) { 'Familiar streams of magic blend with the weave of your Aura of Tongues spell and you feel your agility increase.' }
  let(:released) { 'You release the Resolve symbiosis.' }
  let(:faded) { 'You pause for a moment as the details of the Resolve symbiosis fade from your mind.' }
  let(:none_known) { "But you haven't prepared a symbiosis!" }
  let(:prompt) { "Are you sure you'd like to remove the Resolve symbiosis from your memory?  Repeat this command in 30 seconds to confirm." }
  let(:wiped) { 'You intentionally wipe the Resolve symbiosis from your memory.' }
  let(:perc_idle) { 'You remember a way to combine the weaves of the Resolve symbiosis with another spell.' }
  let(:perc_idle_cr) { "You remember a way to combine the weaves of the Resolve symbiosis with another spell.\r" }
  let(:perc_prepared) { 'You remember a way to combine the weaves of the Resolve symbiosis with another spell.  You are prepared to integrate this symbiosis with the next spell you cast.' }
  let(:t0) { Time.at(1_767_000_000) }

  before { described_class.reset! }
  after { described_class.reset! }

  it 'starts unknown with no forget prompt pending' do
    expect(described_class.prepared).to be_nil
    expect(described_class.wipe_armed?(t0)).to be false
  end

  describe '.observe' do
    it 'marks a symbiosis prepared on the prepare reply and on preparing twice' do
      described_class.observe(recall)
      expect(described_class.prepared).to be true
      described_class.prepared = false
      described_class.observe(already)
      expect(described_class.prepared).to be true
    end

    it 'clears it when a cast uses it, whatever stat the symbiosis raises' do
      [consumed, consumed_agility].each do |line|
        described_class.prepared = true
        described_class.observe(line)
        expect(described_class.prepared).to be false
      end
    end

    it 'clears it when it is released, fades, or there is none' do
      [released, faded, none_known].each do |line|
        described_class.prepared = true
        described_class.observe(line)
        expect(described_class.prepared).to be false
      end
    end

    it 'reads PERCEIVE: prepared only when the second sentence is on the line' do
      described_class.observe(perc_prepared)
      expect(described_class.prepared).to be true
      described_class.observe(perc_idle)
      expect(described_class.prepared).to be false
      described_class.prepared = true
      described_class.observe(perc_idle_cr)
      expect(described_class.prepared).to be false
    end

    it 'records the forget prompt and arms the wipe guard for its window' do
      described_class.prepared = true
      described_class.observe(prompt, t0)
      expect(described_class.prepared).to be false
      expect(described_class.wipe_armed?(t0 + 29)).to be true
      expect(described_class.wipe_armed?(t0 + described_class::WIPE_CONFIRM_WINDOW - 0.1)).to be true
      expect(described_class.wipe_armed?(t0 + described_class::WIPE_CONFIRM_WINDOW)).to be false
    end

    it 'disarms the guard once the research is wiped' do
      described_class.observe(prompt, t0)
      described_class.observe(wiped, t0 + 30)
      expect(described_class.wipe_armed?(t0 + 31)).to be false
      expect(described_class.prepared).to be false
    end

    it 'reads lines that arrive with leading tags' do
      described_class.observe("<pushStream id='percWindow'/>#{recall}")
      expect(described_class.prepared).to be true
    end

    # Relayed copies must not move the state: a script's DRC echo of a reply
    # (verbatim shape from logs), speech, or channel chatter.
    [
      '<pushBold/>DRC: &gt; Are you sure you\'d like to remove the Resolve symbiosis from your memory?  Repeat this command in 30 seconds to confirm.<popBold/>',
      'DRC: > Familiar streams of magic blend with the weave of your Rage of the Clans spell and you feel your discipline increase.',
      'Sitch says, "You release the Resolve symbiosis."',
      '[DRPrime]-DR:Itheron: "Accidentally have a symbiosis prepared?"'
    ].each do |line|
      it "ignores the relayed line #{line[0, 40].inspect}" do
        described_class.prepared = true
        described_class.observe(line, t0)
        expect(described_class.prepared).to be true
        expect(described_class.wipe_armed?(t0)).to be false
      end
    end

    it 'ignores unrelated lines' do
      described_class.prepared = true
      described_class.observe('You gesture.')
      described_class.observe("You don't have a spell prepared!")
      expect(described_class.prepared).to be true
    end

    # DragonRealms logs, outdoorsmanship + buff-watcher: the trainer prepares a
    # symbiosis, a buff script pauses it and casts its own spell, which takes
    # the symbiosis; the trainer's own cast then finds no spell prepared.
    it 'ends not-prepared after another script casts the prepared symbiosis away' do
      [
        recall,
        'You trace an angular sigil in the air, shaping the pattern of the Redeemer\'s Pride spell.',
        "You let your concentration lapse and feel the spell's energies dissipate.",
        'You trace an angular sigil in the air, shaping the pattern of the Rage of the Clans spell.',
        consumed,
        "You don't have a spell prepared!"
      ].each { |line| described_class.observe(line) }
      expect(described_class.prepared).to be false
    end
  end

  describe '.reset!' do
    it 'forgets the state and the prompt' do
      described_class.observe(recall)
      described_class.observe(prompt, Time.now)
      described_class.reset!
      expect(described_class.prepared).to be_nil
      expect(described_class.wipe_armed?).to be false
    end
  end
end
